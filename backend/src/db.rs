//! SQLite access: WAL so the hook (a separate process) and the daemon write concurrently,
//! plus versioned migrations through `PRAGMA user_version`.
use anyhow::Result;
use rusqlite::Connection;
use std::path::Path;

const MIGRATIONS: &[&str] = &[
    // v1
    "CREATE TABLE tickets(key TEXT PRIMARY KEY, repo TEXT NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL DEFAULT '',
       status TEXT NOT NULL DEFAULT 'todo', priority INTEGER NOT NULL DEFAULT 3, project TEXT, cluster TEXT, blocked_by TEXT,
       session TEXT, rank REAL NOT NULL DEFAULT 0, created TEXT NOT NULL, updated TEXT NOT NULL);
     CREATE INDEX tickets_project ON tickets(project);
     CREATE TABLE sessions(id TEXT PRIMARY KEY, repo TEXT, cwd TEXT, started TEXT, last_seen TEXT, ended TEXT,
       head_start TEXT, head_end TEXT, tmux_pane TEXT, state TEXT, state_detail TEXT, state_at TEXT,
       transcript TEXT, last_message TEXT, last_prompt TEXT, trail TEXT);
     CREATE TABLE events(id INTEGER PRIMARY KEY, ticket TEXT, session TEXT, kind TEXT NOT NULL, text TEXT NOT NULL DEFAULT '', at TEXT NOT NULL);
     CREATE INDEX events_ticket ON events(ticket);
     CREATE TABLE repos(name TEXT PRIMARY KEY, path TEXT NOT NULL);
     CREATE TABLE projects(name TEXT PRIMARY KEY, palaver TEXT, services TEXT);
     CREATE TABLE prompts(session TEXT NOT NULL, at TEXT NOT NULL);
     CREATE INDEX prompts_at ON prompts(at);
     CREATE TABLE links(ticket TEXT, kind TEXT, ref TEXT, title TEXT, path TEXT, why TEXT, at TEXT, PRIMARY KEY(ticket, kind, ref));
     CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);",
    // v2: a project's home repo, so planned tickets can be added before the project has any
    "ALTER TABLE projects ADD COLUMN repo TEXT;
     UPDATE projects SET repo = name WHERE repo IS NULL AND name IN (SELECT name FROM repos);",
    // v3: accounts (clients) and items ingested from external sources
    "CREATE TABLE accounts(name TEXT PRIMARY KEY, color TEXT);
     ALTER TABLE projects ADD COLUMN account TEXT;
     CREATE TABLE items(id INTEGER PRIMARY KEY, source TEXT NOT NULL, ext_id TEXT NOT NULL, account TEXT, project TEXT,
       title TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'todo', due TEXT, url TEXT, updated TEXT, done_at TEXT, ticket TEXT,
       UNIQUE(source, ext_id));
     CREATE INDEX items_ticket ON items(ticket);",
    // v4: the XP ledger; every closed ticket so far is worth one item award, so history and level carry over
    "CREATE TABLE xp(id INTEGER PRIMARY KEY, at TEXT NOT NULL, kind TEXT NOT NULL, ref TEXT, amount INTEGER NOT NULL, detail TEXT NOT NULL DEFAULT '');
     CREATE INDEX xp_at ON xp(at);
     CREATE INDEX xp_ref ON xp(ref);
     INSERT INTO xp(at, kind, ref, amount, detail)
       SELECT e.at, 'item', 'adhd:' || e.ticket, 10, COALESCE(t.title, '')
       FROM events e LEFT JOIN tickets t ON t.key = e.ticket WHERE e.kind = 'closed' AND e.ticket IS NOT NULL ORDER BY e.id;",
    // v5: pomodoro blocks, rounds (a block fought against a lineup of bosses) and the signals that score them
    "CREATE TABLE focus(id INTEGER PRIMARY KEY, ref TEXT, kind TEXT NOT NULL DEFAULT 'focus', planned_min INTEGER NOT NULL,
       started TEXT NOT NULL, ended TEXT, outcome TEXT CHECK(outcome IN ('completed','abandoned','superseded')));
     CREATE INDEX focus_ended ON focus(ended);
     CREATE TABLE rounds(id INTEGER PRIMARY KEY, focus_id INTEGER NOT NULL, fight INTEGER, lineup TEXT NOT NULL,
       started TEXT NOT NULL, ended TEXT, outcome TEXT CHECK(outcome IN ('completed','abandoned')), xp INTEGER, breakdown TEXT);
     CREATE TABLE round_signals(round INTEGER NOT NULL, at TEXT NOT NULL, kind TEXT NOT NULL, boss TEXT, value TEXT);
     CREATE INDEX round_signals_round ON round_signals(round);",
    // v6: fights (groups of bosses), their bosses (a ticket is in at most one fight) and the ACP session behind a Claude boss
    "CREATE TABLE fights(id INTEGER PRIMARY KEY, created TEXT NOT NULL, ended TEXT);
     CREATE TABLE bosses(fight INTEGER NOT NULL, ticket TEXT NOT NULL, agent INTEGER NOT NULL DEFAULT 1, joined TEXT NOT NULL,
       PRIMARY KEY(fight, ticket));
     CREATE UNIQUE INDEX bosses_ticket ON bosses(ticket);
     CREATE TABLE acp_sessions(key TEXT PRIMARY KEY, session_id TEXT, cwd TEXT NOT NULL, kind TEXT NOT NULL, started TEXT NOT NULL, ended TEXT);",
    // v7: local changes to external items that the Cowork job still has to write back to the source; `acked` is the ack time
    "CREATE TABLE outbox(id INTEGER PRIMARY KEY, source TEXT NOT NULL, ext_id TEXT NOT NULL, op TEXT NOT NULL, payload TEXT NOT NULL DEFAULT '{}',
       at TEXT NOT NULL, acked TEXT);
     CREATE INDEX outbox_item ON outbox(source, ext_id);
     CREATE INDEX outbox_pending ON outbox(id) WHERE acked IS NULL;",
    // v8: one row per ACP turn, the history of a session; `kind` is `seed` (the briefing) or `user`, `reply` is the raw
    // message and `tools` a JSON array whose `offset` places each call in it
    "CREATE TABLE acp_turns(id INTEGER PRIMARY KEY, key TEXT NOT NULL, session TEXT, kind TEXT NOT NULL DEFAULT 'user',
       started TEXT NOT NULL, ended TEXT NOT NULL, prompt TEXT NOT NULL, reply TEXT NOT NULL,
       tools TEXT NOT NULL DEFAULT '[]', stop_reason TEXT, error TEXT);
     CREATE INDEX acp_turns_key ON acp_turns(key, id);",
    // v9: account and board-project settings (NULL on a board project = inherit from the account), an ADHDev ticket's
    // due date, and a local due-date override of an external item (NULL = none, '' = cleared locally)
    "ALTER TABLE accounts ADD COLUMN display_name TEXT;
     ALTER TABLE accounts ADD COLUMN kind TEXT;
     ALTER TABLE accounts ADD COLUMN status TEXT;
     ALTER TABLE accounts ADD COLUMN description TEXT;
     ALTER TABLE accounts ADD COLUMN contacts TEXT;
     ALTER TABLE accounts ADD COLUMN palaver TEXT;
     ALTER TABLE accounts ADD COLUMN notion_client TEXT;
     ALTER TABLE accounts ADD COLUMN jira_mode TEXT;
     ALTER TABLE accounts ADD COLUMN jira_site TEXT;
     ALTER TABLE accounts ADD COLUMN due_edits TEXT;
     ALTER TABLE accounts ADD COLUMN archive_days INTEGER;
     ALTER TABLE accounts ADD COLUMN default_repo TEXT;
     CREATE TABLE board_projects(account TEXT NOT NULL, name TEXT NOT NULL, description TEXT, status TEXT,
       start TEXT, end_date TEXT, tags TEXT, contacts TEXT, palaver TEXT, notion_project TEXT, repo TEXT,
       jira_mode TEXT, jql TEXT, due_edits TEXT, archive_days INTEGER, import_target TEXT,
       PRIMARY KEY(account, name));
     ALTER TABLE tickets ADD COLUMN due TEXT;
     ALTER TABLE items ADD COLUMN due_local TEXT;",
    // v10: the product was renamed cockpit -> ADHDev; stored pane refs and item refs switch their `cockpit:` prefix to `adhd:`
    "UPDATE sessions SET tmux_pane = 'adhd:' || substr(tmux_pane, 9) WHERE tmux_pane LIKE 'cockpit:%';
     UPDATE xp SET ref = 'adhd:' || substr(ref, 9) WHERE ref LIKE 'cockpit:%';
     UPDATE focus SET ref = 'adhd:' || substr(ref, 9) WHERE ref LIKE 'cockpit:%';",
    // v11: workflow. A ticket's phase (NULL = no workflow) and the two flags Claude sets at a gate; a project's ship
    // mode (NULL = local) and the command that runs after a local ship
    "ALTER TABLE tickets ADD COLUMN phase TEXT;
     ALTER TABLE tickets ADD COLUMN ready INTEGER NOT NULL DEFAULT 0;
     ALTER TABLE tickets ADD COLUMN confirmed INTEGER NOT NULL DEFAULT 0;
     ALTER TABLE projects ADD COLUMN ship_mode TEXT;
     ALTER TABLE projects ADD COLUMN after_ship TEXT;",
    // v12: what the user sees of a turn's prompt when it differs from what Claude got (NULL = the prompt itself)
    "ALTER TABLE acp_turns ADD COLUMN shown TEXT;",
    // v13: git HEAD at a turn's start and end, and the files left uncommitted at its end (JSON array): the route's footprint
    "ALTER TABLE acp_turns ADD COLUMN head_before TEXT;
     ALTER TABLE acp_turns ADD COLUMN head_after TEXT;
     ALTER TABLE acp_turns ADD COLUMN dirty TEXT;",
    "CREATE TABLE notes(
        id INTEGER PRIMARY KEY, key TEXT NOT NULL, title TEXT NOT NULL,
        lines TEXT NOT NULL DEFAULT '[]', was TEXT NOT NULL DEFAULT '[]',
        pinned INTEGER NOT NULL DEFAULT 0, suggested INTEGER NOT NULL DEFAULT 0, away INTEGER NOT NULL DEFAULT 0,
        by TEXT NOT NULL DEFAULT 'you', turn INTEGER, x REAL, y REAL, created TEXT NOT NULL);
     CREATE INDEX notes_key ON notes(key);",
    // v15: a branched session's parent session and the parent turn it branched from
    "ALTER TABLE acp_sessions ADD COLUMN parent_key TEXT;
     ALTER TABLE acp_sessions ADD COLUMN parent_turn INTEGER;",
    // v16: the ladder editor's units: one failing test to make pass, with what its last run recorded
    "CREATE TABLE units(id INTEGER PRIMARY KEY, ticket TEXT NOT NULL, idx INTEGER NOT NULL, title TEXT NOT NULL,
       test_name TEXT NOT NULL DEFAULT '', test_code TEXT NOT NULL DEFAULT '', check_cmd TEXT NOT NULL DEFAULT '',
       card TEXT NOT NULL DEFAULT '', files TEXT NOT NULL DEFAULT '[]',
       status TEXT NOT NULL DEFAULT 'todo' CHECK(status IN ('todo','red','green','stopped')),
       tries INTEGER NOT NULL DEFAULT 0, help_level INTEGER NOT NULL DEFAULT 0,
       red_msg TEXT, green_msg TEXT, secs REAL, diff TEXT, change TEXT, steps TEXT NOT NULL DEFAULT '[]',
       started TEXT, greened TEXT);
     CREATE INDEX units_ticket ON units(ticket, idx);",
    // v17: Claude's pseudocode summaries, keyed by a hash of the prompt version and the file content
    "CREATE TABLE pseudo_cache(hash TEXT PRIMARY KEY, prompt_version TEXT NOT NULL, json TEXT NOT NULL, created TEXT NOT NULL);",
    // v18: pieces of code the reader blurred as one, found again by their first line's text; '' is a summary Claude failed to give
    "CREATE TABLE pieces(id INTEGER PRIMARY KEY, repo TEXT NOT NULL, path TEXT NOT NULL, first_line TEXT NOT NULL,
       start_line INTEGER NOT NULL, end_line INTEGER NOT NULL, summary TEXT NOT NULL DEFAULT '', created TEXT NOT NULL);
     CREATE INDEX pieces_file ON pieces(repo, path);",
    // v19: Claude's one-line notes on focus-lane cards, keyed by a hash of the prompt version, the card and (for task notes) the ticket
    "CREATE TABLE lane_cache(hash TEXT PRIMARY KEY, prompt_version TEXT NOT NULL, json TEXT NOT NULL, created TEXT NOT NULL);",
];

pub fn open(path: &Path) -> Result<Connection> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let conn = Connection::open(path)?;
    conn.busy_timeout(std::time::Duration::from_millis(2000))?;
    conn.pragma_update(None, "journal_mode", "WAL")?;
    migrate(&conn)?;
    // clients created before colours were assigned (or by an older build) get theirs here
    crate::projects::fill_account_colors(&conn)?;
    Ok(conn)
}

pub fn migrate(conn: &Connection) -> Result<()> {
    let have: usize = conn.pragma_query_value(None, "user_version", |r| r.get(0))?;
    for (i, sql) in MIGRATIONS.iter().enumerate().skip(have) {
        conn.execute_batch(&format!("BEGIN;{sql};PRAGMA user_version={};COMMIT;", i + 1))?;
    }
    Ok(())
}

#[cfg(test)]
pub fn temp_db() -> (tempdir::Dir, Connection) {
    let d = tempdir::Dir::new();
    let c = open(&d.path().join("t.db")).unwrap();
    (d, c)
}

#[cfg(test)]
pub mod tempdir {
    use std::path::{Path, PathBuf};
    use std::sync::atomic::{AtomicU32, Ordering};

    static N: AtomicU32 = AtomicU32::new(0);

    pub struct Dir(PathBuf);

    #[allow(clippy::new_without_default)]
    impl Dir {
        pub fn new() -> Self {
            let p = std::env::temp_dir().join(format!(
                "adhd-t-{}-{}",
                std::process::id(),
                N.fetch_add(1, Ordering::SeqCst)
            ));
            std::fs::create_dir_all(&p).unwrap();
            Dir(p)
        }
        pub fn path(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn migrates_once_and_uses_wal() {
        let (d, c) = temp_db();
        let v: usize = c.pragma_query_value(None, "user_version", |r| r.get(0)).unwrap();
        assert_eq!(v, MIGRATIONS.len());
        let mode: String = c.pragma_query_value(None, "journal_mode", |r| r.get(0)).unwrap();
        assert_eq!(mode, "wal");
        drop(c);
        open(&d.path().join("t.db")).unwrap(); // reopening is a no-op
    }

    #[test]
    fn v10_rewrites_cockpit_ref_prefixes() {
        let d = tempdir::Dir::new();
        let path = d.path().join("old.db");
        let c = Connection::open(&path).unwrap();
        for (i, sql) in MIGRATIONS.iter().take(9).enumerate() {
            c.execute_batch(&format!("BEGIN;{sql};PRAGMA user_version={};COMMIT;", i + 1)).unwrap();
        }
        c.execute_batch(
            "INSERT INTO sessions(id, tmux_pane) VALUES('s1','cockpit:%12'),('s2','%3'),('s3',NULL);
             INSERT INTO xp(at,kind,ref,amount) VALUES('x','item','cockpit:A-1',10),('x','item','secretary:n1',10);
             INSERT INTO focus(ref,planned_min,started) VALUES('cockpit:A-1',25,'x'),(NULL,25,'x');",
        )
        .unwrap();
        drop(c);
        let c = open(&path).unwrap();
        let col = |sql: &str| -> Vec<Option<String>> {
            c.prepare(sql).unwrap().query_map([], |r| r.get(0)).unwrap().map(|x| x.unwrap()).collect()
        };
        assert_eq!(
            col("SELECT tmux_pane FROM sessions ORDER BY id"),
            [Some("adhd:%12".into()), Some("%3".into()), None]
        );
        assert_eq!(col("SELECT ref FROM xp ORDER BY id"), [Some("adhd:A-1".into()), Some("secretary:n1".into())]);
        assert_eq!(col("SELECT ref FROM focus ORDER BY id"), [Some("adhd:A-1".into()), None]);
    }

    #[test]
    fn v13_adds_the_turn_heads_with_old_turns_unchanged() {
        let d = tempdir::Dir::new();
        let path = d.path().join("old.db");
        let c = Connection::open(&path).unwrap();
        for (i, sql) in MIGRATIONS.iter().take(12).enumerate() {
            c.execute_batch(&format!("BEGIN;{sql};PRAGMA user_version={};COMMIT;", i + 1)).unwrap();
        }
        c.execute_batch(
            "INSERT INTO acp_turns(key,kind,started,ended,prompt,reply) VALUES('A-1','user','x','y','p','r');",
        )
        .unwrap();
        drop(c);
        let c = open(&path).unwrap();
        let r: (String, Option<String>, Option<String>, Option<String>) = c
            .query_row("SELECT prompt, head_before, head_after, dirty FROM acp_turns", [], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
            })
            .unwrap();
        assert_eq!(r, ("p".into(), None, None, None));
    }

    #[test]
    fn v11_adds_the_workflow_columns_with_old_rows_unchanged() {
        let d = tempdir::Dir::new();
        let path = d.path().join("old.db");
        let c = Connection::open(&path).unwrap();
        for (i, sql) in MIGRATIONS.iter().take(10).enumerate() {
            c.execute_batch(&format!("BEGIN;{sql};PRAGMA user_version={};COMMIT;", i + 1)).unwrap();
        }
        c.execute_batch(
            "INSERT INTO tickets(key,repo,title,created,updated) VALUES('A-1','r','t','x','x');
             INSERT INTO projects(name) VALUES('P');",
        )
        .unwrap();
        drop(c);
        let c = open(&path).unwrap();
        let t = rows(&c, "SELECT phase, ready, confirmed FROM tickets", []).unwrap();
        assert_eq!(t[0], serde_json::json!({"phase": null, "ready": 0, "confirmed": 0}));
        let p = rows(&c, "SELECT ship_mode, after_ship FROM projects", []).unwrap();
        assert_eq!(p[0], serde_json::json!({"ship_mode": null, "after_ship": null}));
    }

    #[test]
    fn v14_adds_notes_to_a_v13_database() {
        let d = tempdir::Dir::new();
        let path = d.path().join("old.db");
        let c = Connection::open(&path).unwrap();
        for (i, sql) in MIGRATIONS.iter().take(13).enumerate() {
            c.execute_batch(&format!("BEGIN;{sql};PRAGMA user_version={};COMMIT;", i + 1)).unwrap();
        }
        drop(c);
        let c = open(&path).unwrap();
        c.execute("INSERT INTO notes(key, title, created) VALUES('A-1','t','x')", []).unwrap();
        let v: usize = c.pragma_query_value(None, "user_version", |r| r.get(0)).unwrap();
        assert_eq!(v, MIGRATIONS.len());
    }

    #[test]
    fn v15_adds_branch_links_to_a_v14_database() {
        let d = tempdir::Dir::new();
        let path = d.path().join("old.db");
        let c = Connection::open(&path).unwrap();
        for (i, sql) in MIGRATIONS.iter().take(14).enumerate() {
            c.execute_batch(&format!("BEGIN;{sql};PRAGMA user_version={};COMMIT;", i + 1)).unwrap();
        }
        c.execute("INSERT INTO acp_sessions(key,cwd,kind,started) VALUES('A-1','/','ticket','x')", []).unwrap();
        drop(c);
        let c = open(&path).unwrap();
        c.execute("UPDATE acp_sessions SET parent_key='A-0', parent_turn=3", []).unwrap();
        let got: (Option<String>, Option<i64>) = c
            .query_row("SELECT parent_key, parent_turn FROM acp_sessions", [], |r| Ok((r.get(0)?, r.get(1)?)))
            .unwrap();
        assert_eq!(got, (Some("A-0".into()), Some(3)));
        let v: usize = c.pragma_query_value(None, "user_version", |r| r.get(0)).unwrap();
        assert_eq!(v, MIGRATIONS.len());
    }

    #[test]
    fn v16_adds_units_to_a_v15_database() {
        let d = tempdir::Dir::new();
        let path = d.path().join("old.db");
        let c = Connection::open(&path).unwrap();
        for (i, sql) in MIGRATIONS.iter().take(15).enumerate() {
            c.execute_batch(&format!("BEGIN;{sql};PRAGMA user_version={};COMMIT;", i + 1)).unwrap();
        }
        drop(c);
        let c = open(&path).unwrap();
        c.execute("INSERT INTO units(ticket, idx, title) VALUES('A-1', 1, 'first')", []).unwrap();
        let got: (String, String, i64) = c
            .query_row("SELECT status, steps, tries FROM units", [], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .unwrap();
        assert_eq!(got, ("todo".into(), "[]".into(), 0));
        assert!(c.execute("UPDATE units SET status='won'", []).is_err());
        let v: usize = c.pragma_query_value(None, "user_version", |r| r.get(0)).unwrap();
        assert_eq!(v, MIGRATIONS.len());
    }

    #[test]
    fn v17_adds_the_pseudo_cache_to_a_v16_database() {
        let d = tempdir::Dir::new();
        let path = d.path().join("old.db");
        let c = Connection::open(&path).unwrap();
        for (i, sql) in MIGRATIONS.iter().take(16).enumerate() {
            c.execute_batch(&format!("BEGIN;{sql};PRAGMA user_version={};COMMIT;", i + 1)).unwrap();
        }
        drop(c);
        let c = open(&path).unwrap();
        c.execute("INSERT INTO pseudo_cache(hash, prompt_version, json, created) VALUES('h','1','{}','x')", [])
            .unwrap();
        assert!(c
            .execute("INSERT INTO pseudo_cache(hash, prompt_version, json, created) VALUES('h','1','{}','x')", [])
            .is_err());
        let v: usize = c.pragma_query_value(None, "user_version", |r| r.get(0)).unwrap();
        assert_eq!(v, MIGRATIONS.len());
    }

    #[test]
    fn v19_adds_the_lane_cache_to_a_v18_database() {
        let d = tempdir::Dir::new();
        let path = d.path().join("old.db");
        let c = Connection::open(&path).unwrap();
        for (i, sql) in MIGRATIONS.iter().take(18).enumerate() {
            c.execute_batch(&format!("BEGIN;{sql};PRAGMA user_version={};COMMIT;", i + 1)).unwrap();
        }
        drop(c);
        let c = open(&path).unwrap();
        let ins = "INSERT INTO lane_cache(hash, prompt_version, json, created) VALUES('h','1','{}','x')";
        c.execute(ins, []).unwrap();
        assert!(c.execute(ins, []).is_err());
        let v: usize = c.pragma_query_value(None, "user_version", |r| r.get(0)).unwrap();
        assert_eq!(v, MIGRATIONS.len());
    }

    #[test]
    fn v18_adds_pieces_to_a_v17_database() {
        let d = tempdir::Dir::new();
        let path = d.path().join("old.db");
        let c = Connection::open(&path).unwrap();
        for (i, sql) in MIGRATIONS.iter().take(17).enumerate() {
            c.execute_batch(&format!("BEGIN;{sql};PRAGMA user_version={};COMMIT;", i + 1)).unwrap();
        }
        drop(c);
        let c = open(&path).unwrap();
        c.execute(
            "INSERT INTO pieces(repo, path, first_line, start_line, end_line, created) VALUES('r','a.rs','fn a() {',3,9,'x')",
            [],
        )
        .unwrap();
        let got: (String, i64) =
            c.query_row("SELECT summary, id FROM pieces", [], |r| Ok((r.get(0)?, r.get(1)?))).unwrap();
        assert_eq!(got, ("".into(), 1), "a piece without a summary yet is empty, not null");
        let v: usize = c.pragma_query_value(None, "user_version", |r| r.get(0)).unwrap();
        assert_eq!(v, MIGRATIONS.len());
    }

    #[test]
    fn v4_backfills_xp_from_closed_events_and_migrating_again_changes_nothing() {
        let d = tempdir::Dir::new();
        let path = d.path().join("old.db");
        let c = Connection::open(&path).unwrap();
        for (i, sql) in MIGRATIONS.iter().take(2).enumerate() {
            c.execute_batch(&format!("BEGIN;{sql};PRAGMA user_version={};COMMIT;", i + 1)).unwrap();
        }
        c.execute_batch(
            "INSERT INTO tickets(key,repo,title,created,updated) VALUES('A-1','r','first','x','x'),('A-2','r','second','x','x');
             INSERT INTO events(ticket,kind,at) VALUES('A-1','closed','2026-11-01T10:00:00.000Z'),('A-1','created','2026-10-01T10:00:00.000Z'),
               ('A-2','closed','2026-11-02T10:00:00.000Z');",
        )
        .unwrap();
        drop(c);
        let c = open(&path).unwrap();
        let v: usize = c.pragma_query_value(None, "user_version", |r| r.get(0)).unwrap();
        assert_eq!(v, MIGRATIONS.len());
        let got = rows(&c, "SELECT at, kind, ref, amount, detail FROM xp ORDER BY id", []).unwrap();
        assert_eq!(got.len(), 2, "{got:?}");
        assert_eq!(got[0]["ref"], "adhd:A-1");
        assert_eq!((got[0]["kind"].as_str(), got[0]["amount"].as_i64()), (Some("item"), Some(10)));
        assert_eq!(got[1]["detail"], "second");
        drop(c);
        let c = open(&path).unwrap();
        assert_eq!(rows(&c, "SELECT * FROM xp", []).unwrap().len(), 2);
        assert!(c.prepare("SELECT outcome FROM focus").is_ok() && c.prepare("SELECT breakdown FROM rounds").is_ok());
        assert!(c.prepare("SELECT value FROM round_signals").is_ok());
        assert!(c
            .execute("INSERT INTO focus(kind, planned_min, started, outcome) VALUES('focus',1,'x','won')", [])
            .is_err());
        assert!(
            c.prepare("SELECT agent FROM bosses").is_ok() && c.prepare("SELECT session_id FROM acp_sessions").is_ok()
        );
        assert!(c.prepare("SELECT ended FROM fights").is_ok());
        assert!(c.prepare("SELECT payload, acked FROM outbox").is_ok());
        assert!(c.prepare("SELECT reply, tools, stop_reason FROM acp_turns").is_ok());
        assert!(c.prepare("SELECT head_before, head_after, dirty FROM acp_turns").is_ok());
        assert!(c.prepare("SELECT account FROM projects").is_ok() && c.prepare("SELECT ticket FROM items").is_ok());
        assert!(c.prepare("SELECT due_edits, archive_days FROM accounts").is_ok());
        assert!(c.prepare("SELECT import_target FROM board_projects").is_ok());
        assert!(c.prepare("SELECT due FROM tickets").is_ok() && c.prepare("SELECT due_local FROM items").is_ok());
    }
}

/// Runs a query and returns every row as a JSON object keyed by column name.
pub fn rows(conn: &Connection, sql: &str, params: impl rusqlite::Params) -> Result<Vec<serde_json::Value>> {
    use rusqlite::types::ValueRef;
    let mut st = conn.prepare(sql)?;
    let names: Vec<String> = st.column_names().iter().map(|s| s.to_string()).collect();
    let out = st
        .query_map(params, |r| {
            let mut o = serde_json::Map::new();
            for (i, n) in names.iter().enumerate() {
                o.insert(
                    n.clone(),
                    match r.get_ref(i)? {
                        ValueRef::Null => serde_json::Value::Null,
                        ValueRef::Integer(v) => v.into(),
                        ValueRef::Real(v) => v.into(),
                        ValueRef::Text(t) => String::from_utf8_lossy(t).into_owned().into(),
                        ValueRef::Blob(_) => serde_json::Value::Null,
                    },
                );
            }
            Ok(serde_json::Value::Object(o))
        })?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(out)
}
