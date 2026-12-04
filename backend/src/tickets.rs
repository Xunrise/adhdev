//! Tickets, their event log and context links.
use crate::util::{git, now_iso};
use anyhow::{anyhow, bail, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde::Serialize;
use serde_json::{Map, Value};
use std::path::Path;

pub const STATUSES: [&str; 5] = ["backlog", "todo", "doing", "done", "canceled"];
/// The workflow's phases in order; a ticket's phase is NULL until it enters the workflow.
pub const PHASES: [&str; 5] = ["proto", "spec", "plan", "build", "ship"];
const EDITABLE: [&str; 11] =
    ["title", "body", "status", "priority", "project", "blocked_by", "rank", "cluster", "phase", "ready", "confirmed"];

#[derive(Debug, Clone, Serialize)]
pub struct Ticket {
    pub key: String,
    pub repo: String,
    pub title: String,
    pub body: String,
    pub status: String,
    pub priority: i64,
    pub project: Option<String>,
    pub cluster: Option<String>,
    pub blocked_by: Option<String>,
    pub session: Option<String>,
    pub rank: f64,
    pub created: String,
    pub updated: String,
    pub phase: Option<String>,
    pub ready: bool,
    pub confirmed: bool,
}

const COLS: &str =
    "key,repo,title,body,status,priority,project,cluster,blocked_by,session,rank,created,updated,phase,ready,confirmed";

impl Ticket {
    pub fn from_row(r: &rusqlite::Row) -> rusqlite::Result<Self> {
        Ok(Ticket {
            key: r.get(0)?,
            repo: r.get(1)?,
            title: r.get(2)?,
            body: r.get(3)?,
            status: r.get(4)?,
            priority: r.get(5)?,
            project: r.get(6)?,
            cluster: r.get(7)?,
            blocked_by: r.get(8)?,
            session: r.get(9)?,
            rank: r.get(10)?,
            created: r.get(11)?,
            updated: r.get(12)?,
            phase: r.get(13)?,
            ready: r.get(14)?,
            confirmed: r.get(15)?,
        })
    }
}

#[derive(Debug, Default)]
pub struct NewTicket {
    pub repo: String,
    pub title: String,
    pub body: String,
    pub project: Option<String>,
    pub cluster: Option<String>,
    pub blocked_by: Option<String>,
    pub priority: Option<i64>,
    pub status: Option<String>,
}

/// The main checkout a path belongs to (worktrees resolve to their main repo); None outside a git repo.
pub fn main_checkout(cwd: &str) -> Option<String> {
    let common = git(cwd, &["rev-parse", "--path-format=absolute", "--git-common-dir"]);
    Path::new(&common).parent().filter(|_| !common.is_empty()).map(|p| p.to_string_lossy().into_owned())
}

/// The main checkout a path belongs to (a non-git path stands for itself); remembered in `repos`.
pub fn repo_at(conn: &Connection, cwd: &str) -> Result<String> {
    let path = main_checkout(cwd).unwrap_or_else(|| cwd.to_string());
    remember_repo(conn, &path)
}

/// Stores `path` under its directory name in `repos` and returns that name.
pub fn remember_repo(conn: &Connection, path: &str) -> Result<String> {
    let name = Path::new(path).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| "repo".into());
    conn.execute(
        "INSERT INTO repos(name,path) VALUES(?,?) ON CONFLICT(name) DO UPDATE SET path=excluded.path",
        params![name, path],
    )?;
    Ok(name)
}

pub fn repo_path(conn: &Connection, repo: &str) -> Result<Option<String>> {
    Ok(conn.query_row("SELECT path FROM repos WHERE name=?", [repo], |r| r.get(0)).optional()?)
}

pub fn event(conn: &Connection, ticket: &str, session: Option<&str>, kind: &str, text: &str) -> Result<()> {
    conn.execute(
        "INSERT INTO events(ticket,session,kind,text,at) VALUES(?,?,?,?,?)",
        params![ticket, session, kind, text, now_iso()],
    )?;
    Ok(())
}

pub fn events(conn: &Connection, key: &str) -> Result<Vec<Value>> {
    crate::db::rows(conn, "SELECT * FROM events WHERE ticket=? ORDER BY id", [key])
}

pub fn find(conn: &Connection, key: &str) -> Result<Option<Ticket>> {
    Ok(conn.query_row(&format!("SELECT {COLS} FROM tickets WHERE key=?"), [key], Ticket::from_row).optional()?)
}

pub fn get(conn: &Connection, key: &str) -> Result<Ticket> {
    find(conn, key)?.ok_or_else(|| crate::util::NotFound(format!("no ticket {key}")).into())
}

pub fn all(conn: &Connection) -> Result<Vec<Ticket>> {
    let mut st = conn.prepare(&format!("SELECT {COLS} FROM tickets ORDER BY rank"))?;
    let v = st.query_map([], Ticket::from_row)?.collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(v)
}

/// One row of `recent`: a ticket key and when it last saw activity.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Recent {
    pub key: String,
    pub at: String,
}

/// Open tickets (not done or canceled), newest activity first: the latest of the ticket's own update, its newest
/// event (comment, claim, link, ...), the last time its claiming session was seen and its last ACP turn.
pub fn recent(conn: &Connection, limit: usize) -> Result<Vec<Recent>> {
    let mut st = conn.prepare(
        "SELECT key, MAX(updated,
                    COALESCE((SELECT MAX(at) FROM events e WHERE e.ticket = t.key), ''),
                    COALESCE((SELECT last_seen FROM sessions s WHERE s.id = t.session), ''),
                    COALESCE((SELECT MAX(ended) FROM acp_turns a WHERE a.key = t.key), '')) AS at
         FROM tickets t WHERE status NOT IN ('done', 'canceled') ORDER BY at DESC, key LIMIT ?",
    )?;
    let v = st
        .query_map([limit as i64], |r| Ok(Recent { key: r.get(0)?, at: r.get(1)? }))?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(v)
}

/// All tickets, or those of one project, by rank.
pub fn list(conn: &Connection, project: Option<&str>) -> Result<Vec<Ticket>> {
    let mut st = conn.prepare(&format!("SELECT {COLS} FROM tickets WHERE ?1 IS NULL OR project=?1 ORDER BY rank"))?;
    let v = st.query_map([project], Ticket::from_row)?.collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(v)
}

/// Deletes a ticket with its activity and links and clears blockers pointing at it.
/// Refused while it is a boss in an open fight. Callers wrap several in one transaction.
pub fn delete(conn: &Connection, key: &str) -> Result<()> {
    get(conn, key)?;
    let fighting: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM bosses b JOIN fights f ON f.id=b.fight WHERE b.ticket=? AND f.ended IS NULL)",
        [key],
        |r| r.get(0),
    )?;
    if fighting {
        bail!("{key} is in a fight: flee or defeat it first");
    }
    conn.execute("DELETE FROM events WHERE ticket=?", [key])?;
    conn.execute("DELETE FROM links WHERE ticket=?", [key])?;
    conn.execute("UPDATE tickets SET blocked_by=NULL WHERE blocked_by=?", [key])?;
    conn.execute("DELETE FROM tickets WHERE key=?", [key])?;
    Ok(())
}

pub fn ensure_project(conn: &Connection, name: &str) -> Result<()> {
    conn.execute("INSERT OR IGNORE INTO projects(name) VALUES(?)", [name])?;
    Ok(())
}

fn prefix(repo: &str) -> String {
    let p: String = repo.chars().filter(|c| c.is_ascii_alphabetic()).take(3).collect::<String>().to_uppercase();
    if p.is_empty() {
        "TKT".into()
    } else {
        p
    }
}

fn check_status(s: &str) -> Result<()> {
    if STATUSES.contains(&s) {
        Ok(())
    } else {
        bail!("status must be one of {}", STATUSES.join("|"))
    }
}

fn check_phase(s: &str) -> Result<()> {
    if PHASES.contains(&s) {
        Ok(())
    } else {
        bail!("phase must be one of {} (or null)", PHASES.join("|"))
    }
}

fn check_priority(p: i64) -> Result<()> {
    if (1..=4).contains(&p) {
        Ok(())
    } else {
        bail!("priority must be 1-4")
    }
}

/// Key = first three letters of the repo + running number. The number continues across repos
/// sharing a prefix, so keys stay unique.
pub fn create(conn: &Connection, t: NewTicket) -> Result<String> {
    if t.title.trim().is_empty() {
        bail!("title required");
    }
    let status = t.status.unwrap_or_else(|| "todo".into());
    check_status(&status)?;
    let priority = t.priority.unwrap_or(3);
    check_priority(priority)?;
    let pre = prefix(&t.repo);
    let n: i64 = conn.query_row(
        "SELECT COALESCE(MAX(CAST(substr(key, ?) AS INTEGER)), 0) FROM tickets WHERE key LIKE ?",
        params![pre.len() as i64 + 2, format!("{pre}-%")],
        |r| r.get(0),
    )?;
    let key = format!("{pre}-{}", n + 1);
    let rank: f64 = conn.query_row("SELECT COALESCE(MAX(rank),0)+1 FROM tickets", [], |r| r.get(0))?;
    let project = t.project.filter(|p| !p.is_empty());
    if let Some(p) = &project {
        ensure_project(conn, p)?;
    }
    let now = now_iso();
    conn.execute(
        "INSERT INTO tickets(key,repo,title,body,status,priority,project,cluster,blocked_by,rank,created,updated) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
        params![key, t.repo, t.title, t.body, status, priority, project, t.cluster.filter(|c| !c.is_empty()), t.blocked_by.filter(|b| !b.is_empty()), rank, now, now],
    )?;
    event(conn, &key, None, "created", "")?;
    Ok(key)
}

/// Applies editable fields; empty strings clear. Status and phase changes are logged. A phase change clears `ready`
/// and `confirmed` unless the same call sets them; a forward move pays XP (see `phase_moved`). Callers that need all-or-nothing wrap this in a transaction.
pub fn update(conn: &Connection, key: &str, fields: &Map<String, Value>, session: Option<&str>) -> Result<Ticket> {
    let before = get(conn, key)?;
    for (k, v) in fields {
        if !EDITABLE.contains(&k.as_str()) {
            continue;
        }
        let sql_val: rusqlite::types::Value = match (k.as_str(), v) {
            ("priority", v) => {
                let p = v.as_i64().ok_or_else(|| anyhow!("priority must be a number"))?;
                check_priority(p)?;
                p.into()
            }
            ("rank", v) => v.as_f64().ok_or_else(|| anyhow!("rank must be a number"))?.into(),
            ("ready" | "confirmed", v) => {
                (v.as_bool().ok_or_else(|| anyhow!("{k} must be true or false"))? as i64).into()
            }
            ("phase", Value::Null) => rusqlite::types::Value::Null,
            ("phase", Value::String(s)) if s.is_empty() => rusqlite::types::Value::Null,
            ("phase", v) => {
                check_phase(v.as_str().ok_or_else(|| anyhow!("phase must be a string"))?)?;
                v.as_str().unwrap_or_default().to_string().into()
            }
            (_, Value::Null) => rusqlite::types::Value::Null,
            (_, Value::String(s)) if s.is_empty() && !matches!(k.as_str(), "title" | "body" | "status") => {
                rusqlite::types::Value::Null
            }
            (_, Value::String(s)) => s.clone().into(),
            _ => bail!("{k} must be a string"),
        };
        if k == "status" {
            check_status(v.as_str().unwrap_or_default())?;
        }
        if k == "title" && v.as_str().is_none_or(|s| s.trim().is_empty()) {
            bail!("title required");
        }
        if k == "project" {
            if let Value::String(p) = v {
                if !p.is_empty() {
                    ensure_project(conn, p)?;
                }
            }
        }
        conn.execute(&format!("UPDATE tickets SET {k}=?, updated=? WHERE key=?"), params![sql_val, now_iso(), key])?;
        if k == "status" && before.status != v.as_str().unwrap_or_default() {
            event(conn, key, session, "status", &format!("{} → {}", before.status, v.as_str().unwrap_or_default()))?;
        }
    }
    let after = get(conn, key)?;
    if after.phase != before.phase {
        phase_moved(conn, key, session, &before, &after, fields)?;
    }
    get(conn, key)
}

/// The side effects of a phase change: the event, the flags back to false, and for a forward move from a set phase the
/// clear: `PHASE_XP` once per ticket and phase, and a combo signal on the running round.
fn phase_moved(
    conn: &Connection,
    key: &str,
    session: Option<&str>,
    before: &Ticket,
    after: &Ticket,
    fields: &Map<String, Value>,
) -> Result<()> {
    let name = |p: &Option<String>| p.clone().unwrap_or_else(|| "none".into());
    event(conn, key, session, "phase", &format!("{} → {}", name(&before.phase), name(&after.phase)))?;
    for f in ["ready", "confirmed"] {
        if !fields.contains_key(f) {
            conn.execute(&format!("UPDATE tickets SET {f}=0 WHERE key=?"), [key])?;
        }
    }
    let index = |p: &Option<String>| p.as_deref().and_then(|p| PHASES.iter().position(|x| *x == p));
    let (Some(from), Some(to)) = (index(&before.phase), index(&after.phase)) else { return Ok(()) };
    let r = format!("phase:{key}:{}", PHASES[to]);
    let paid: bool = conn.query_row("SELECT EXISTS(SELECT 1 FROM xp WHERE ref=?)", [&r], |x| x.get(0))?;
    if to > from && !paid {
        let at = now_iso();
        let detail = format!("{key}: {} → {}", PHASES[from], PHASES[to]);
        crate::xp::award_at(conn, &at, "phase", &r, crate::score::PHASE_XP, &detail)?;
        crate::focus::signal_boss(conn, crate::util::now_ms(), "clear", key, None)?;
    }
    Ok(())
}

pub fn claim(conn: &Connection, key: &str, session: &str) -> Result<()> {
    get(conn, key)?;
    conn.execute(
        "UPDATE tickets SET status='doing', session=?, updated=? WHERE key=?",
        params![session, now_iso(), key],
    )?;
    event(conn, key, Some(session), "claimed", "")
}

/// Closing records the summary, the branch and the commits since the session's start HEAD.
pub fn close(conn: &Connection, key: &str, session: Option<&str>, summary: &str) -> Result<()> {
    let ticket = get(conn, key)?;
    let sess: Option<(Option<String>, Option<String>)> = match session {
        Some(s) => conn
            .query_row("SELECT head_start, cwd FROM sessions WHERE id=?", [s], |r| Ok((r.get(0)?, r.get(1)?)))
            .optional()?,
        None => None,
    };
    let (mut branch, mut commits) = (String::new(), String::new());
    if let Some((head, Some(cwd))) = sess {
        branch = git(&cwd, &["branch", "--show-current"]);
        if let Some(h) = head.filter(|h| !h.is_empty()) {
            commits = git(&cwd, &["log", "--oneline", &format!("{h}..HEAD")]);
        }
    }
    conn.execute("UPDATE tickets SET status='done', updated=? WHERE key=?", params![now_iso(), key])?;
    let mut parts = vec![];
    if !summary.is_empty() {
        parts.push(summary.to_string());
    }
    if !branch.is_empty() {
        parts.push(format!("branch: {branch}"));
    }
    if !commits.is_empty() {
        parts.push(format!("commits:\n{commits}"));
    }
    event(conn, key, session, "closed", &parts.join("\n\n"))?;
    let at = now_iso();
    crate::xp::award_item(conn, &at, &format!("adhd:{key}"), &ticket.title)?;
    crate::xp::award_quick(conn, &at, key, &ticket.title)?;
    crate::items::outbox_ticket(conn, key, "done")
}

/// Undoes a close: back to todo, and the item XP goes away. A ticket that is not done is left alone.
pub fn reopen(conn: &Connection, key: &str) -> Result<()> {
    if get(conn, key)?.status != "done" {
        return Ok(());
    }
    conn.execute("UPDATE tickets SET status='todo', updated=? WHERE key=?", params![now_iso(), key])?;
    event(conn, key, None, "reopened", "undone from dash")?;
    crate::xp::revoke(conn, &format!("adhd:{key}"))?;
    crate::items::outbox_ticket(conn, key, "undo")
}

/// `todo` with no blocker or a done blocker, by rank.
pub fn ready(conn: &Connection, repo: Option<&str>) -> Result<Vec<Ticket>> {
    let cols = COLS.split(',').map(|c| format!("i.{c}")).collect::<Vec<_>>().join(",");
    let mut st = conn.prepare(&format!(
        "SELECT {cols} FROM tickets i LEFT JOIN tickets b ON b.key=i.blocked_by
         WHERE i.status='todo' AND (b.key IS NULL OR b.status='done') AND (?1 IS NULL OR i.repo=?1) ORDER BY i.rank"
    ))?;
    let v = st.query_map([repo], Ticket::from_row)?.collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(v)
}

pub fn links(conn: &Connection, key: &str) -> Result<Vec<Value>> {
    crate::db::rows(conn, "SELECT kind, ref, title, path, why, at FROM links WHERE ticket=? ORDER BY at", [key])
}

pub fn add_link(conn: &Connection, key: &str, kind: &str, r: &str, title: &str, path: &str, why: &str) -> Result<()> {
    conn.execute(
        "INSERT OR REPLACE INTO links VALUES(?,?,?,?,?,?,?)",
        params![key, kind, r, title, path, why, now_iso()],
    )?;
    Ok(())
}

pub fn link_case(conn: &Connection, key: &str, case_id: &str, title: &str, url: Option<&str>) -> Result<()> {
    get(conn, key)?;
    add_link(conn, key, "waypoint", case_id, title, url.unwrap_or(""), "")?;
    event(conn, key, None, "context", &format!("Waypoint case: {title}"))
}

/// Tickets a session worked on, as ticket keys, doing first.
pub fn ticket_of_session(conn: &Connection, session: &str) -> Result<Option<Ticket>> {
    Ok(conn
        .query_row(
            &format!("SELECT {COLS} FROM tickets WHERE session=? ORDER BY status='doing' DESC"),
            [session],
            Ticket::from_row,
        )
        .optional()?)
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use crate::db::temp_db;
    use crate::score::{ITEM_XP, QUICK_XP};
    use serde_json::json;

    pub fn new(repo: &str, title: &str) -> NewTicket {
        NewTicket { repo: repo.into(), title: title.into(), ..Default::default() }
    }

    fn session(c: &Connection, key: &str) {
        c.execute(
            "INSERT INTO acp_sessions(key,cwd,kind,started) VALUES(?,'/tmp','claude','2026-12-03T09:00:00Z')",
            [key],
        )
        .unwrap();
    }

    #[test]
    fn recent_orders_open_tickets_by_their_latest_activity() {
        let (_d, c) = temp_db();
        let [a, b, d, z] = ["a", "b", "done", "session"].map(|t| create(&c, new("r", t)).unwrap());
        c.execute("DELETE FROM events", []).unwrap(); // `created` events carry today's time
        let at = |k: &str, ts: &str| c.execute("UPDATE tickets SET updated=? WHERE key=?", [ts, k]).unwrap();
        at(&a, "2026-12-01T10:00:00.000Z");
        at(&b, "2026-12-01T09:00:00.000Z");
        at(&z, "2026-12-01T08:00:00.000Z");
        // A comment lifts b, a session seen later lifts z above both; a done ticket never shows.
        c.execute("INSERT INTO events(ticket,kind,text,at) VALUES(?,'comment','x','2026-12-01T11:00:00.000Z')", [&b])
            .unwrap();
        c.execute("INSERT INTO sessions(id,last_seen) VALUES('s1','2026-12-01T12:00:00.000Z')", []).unwrap();
        c.execute("UPDATE tickets SET session='s1' WHERE key=?", [&z]).unwrap();
        c.execute("UPDATE tickets SET status='done', updated='2026-12-02T00:00:00.000Z' WHERE key=?", [&d]).unwrap();
        let keys: Vec<String> = recent(&c, 10).unwrap().into_iter().map(|r| r.key).collect();
        assert_eq!(keys, [z.clone(), b, a]);
        assert_eq!(recent(&c, 1).unwrap(), [Recent { key: z, at: "2026-12-01T12:00:00.000Z".into() }]);
    }

    #[test]
    fn a_quick_task_pays_a_bonus_once_and_undo_takes_it_back() {
        let (_d, c) = temp_db();
        let k = create(&c, new("r", "between meetings")).unwrap();
        session(&c, &k);
        close(&c, &k, None, "").unwrap();
        assert_eq!(crate::xp::total(&c).unwrap(), ITEM_XP + QUICK_XP);
        close(&c, &k, None, "").unwrap();
        assert_eq!(crate::xp::total(&c).unwrap(), ITEM_XP + QUICK_XP);
        reopen(&c, &k).unwrap();
        assert_eq!(crate::xp::total(&c).unwrap(), 0);
    }

    #[test]
    fn no_quick_bonus_without_claude_or_for_a_round_boss() {
        let (_d, c) = temp_db();
        let solo = create(&c, new("r", "by hand")).unwrap();
        let boss = create(&c, new("r", "planned")).unwrap();
        session(&c, &boss);
        let lineup = crate::focus::parse_lineup(&json!([boss])).unwrap();
        crate::focus::start_round(&c, 0, 25, &lineup, None, None).unwrap();
        close(&c, &solo, None, "").unwrap();
        close(&c, &boss, None, "").unwrap();
        assert_eq!(crate::xp::total(&c).unwrap(), 2 * ITEM_XP);
    }

    #[test]
    fn keys_use_three_letters_and_count_per_prefix() {
        let (_d, c) = temp_db();
        assert_eq!(create(&c, new("demo-repo", "a")).unwrap(), "DEM-1");
        assert_eq!(create(&c, new("demo-repo", "b")).unwrap(), "DEM-2");
        assert_eq!(create(&c, new("wishlang", "c")).unwrap(), "WIS-1");
        // another repo with the same prefix continues the sequence so keys stay unique
        assert_eq!(create(&c, new("demolition", "d")).unwrap(), "DEM-3");
        assert_eq!(create(&c, new("42", "e")).unwrap(), "TKT-1");
    }

    #[test]
    fn ready_respects_blockers_and_rank() {
        let (_d, c) = temp_db();
        let a = create(&c, new("r", "first")).unwrap();
        let b = create(&c, NewTicket { blocked_by: Some(a.clone()), ..new("r", "second") }).unwrap();
        let d = create(&c, new("r", "third")).unwrap();
        create(&c, NewTicket { status: Some("backlog".into()), ..new("r", "not ready") }).unwrap();
        let keys = |c: &Connection| ready(c, None).unwrap().into_iter().map(|t| t.key).collect::<Vec<_>>();
        assert_eq!(keys(&c), vec![a.clone(), d.clone()]);
        update(&c, &a, json!({"status":"done"}).as_object().unwrap(), None).unwrap();
        assert_eq!(keys(&c), vec![b.clone(), d.clone()]);
        update(&c, &d, json!({"rank": 0.5}).as_object().unwrap(), None).unwrap();
        assert_eq!(keys(&c), vec![d, b]);
        assert!(ready(&c, Some("other")).unwrap().is_empty());
    }

    #[test]
    fn status_changes_are_logged_and_validated() {
        let (_d, c) = temp_db();
        let k = create(&c, new("r", "t")).unwrap();
        update(&c, &k, json!({"status":"doing"}).as_object().unwrap(), Some("s1")).unwrap();
        let ev = events(&c, &k).unwrap();
        assert_eq!(ev.last().unwrap()["text"], "todo → doing");
        assert_eq!(ev.last().unwrap()["session"], "s1");
        assert!(update(&c, &k, json!({"status":"nope"}).as_object().unwrap(), None).is_err());
        assert!(update(&c, &k, json!({"priority":9}).as_object().unwrap(), None).is_err());
        // assigning a project creates it; empty string clears the field
        update(&c, &k, json!({"project":"P","cluster":"x"}).as_object().unwrap(), None).unwrap();
        let n: i64 = c.query_row("SELECT count(*) FROM projects WHERE name='P'", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 1);
        let t = update(&c, &k, json!({"cluster":""}).as_object().unwrap(), None).unwrap();
        assert_eq!(t.cluster, None);
    }

    #[test]
    fn a_phase_move_is_logged_validated_and_clears_the_gate_flags() {
        let (_d, c) = temp_db();
        let k = create(&c, new("r", "t")).unwrap();
        let up = |v: Value| update(&c, &k, v.as_object().unwrap(), None);
        let t = up(json!({"phase":"proto","ready":true,"confirmed":true})).unwrap();
        assert_eq!((t.phase.as_deref(), t.ready, t.confirmed), (Some("proto"), true, true), "the call sets them");
        let t = up(json!({"phase":"spec"})).unwrap();
        assert_eq!((t.phase.as_deref(), t.ready, t.confirmed), (Some("spec"), false, false));
        assert_eq!(events(&c, &k).unwrap().last().unwrap()["text"], "proto → spec");
        up(json!({"ready":true})).unwrap();
        let t = up(json!({"phase":"spec"})).unwrap();
        assert!(t.ready, "no change, no reset");
        assert!(up(json!({"phase":"nope"})).is_err() && up(json!({"phase":3})).is_err());
        assert!(up(json!({"ready":"yes"})).is_err());
        assert_eq!(get(&c, &k).unwrap().phase.as_deref(), Some("spec"));
        assert_eq!(up(json!({"phase":null})).unwrap().phase, None);
    }

    #[test]
    fn a_forward_phase_move_pays_once_and_is_a_clear_on_the_round() {
        let (_d, c) = temp_db();
        let k = create(&c, new("r", "t")).unwrap();
        let lineup = crate::focus::parse_lineup(&json!([k])).unwrap();
        crate::focus::start_round(&c, crate::util::now_ms(), 25, &lineup, None, None).unwrap();
        let go = |p: &str| update(&c, &k, json!({"phase": p}).as_object().unwrap(), None).unwrap();
        let total = || crate::xp::total(&c).unwrap();
        go("proto");
        assert_eq!(total(), 0, "entering the workflow pays nothing");
        go("spec");
        assert_eq!(total(), crate::score::PHASE_XP);
        go("proto");
        go("spec");
        assert_eq!(total(), crate::score::PHASE_XP, "a backward move pays nothing and the way forward pays once");
        go("plan");
        assert_eq!(total(), 2 * crate::score::PHASE_XP);
        let refs = crate::db::rows(&c, "SELECT kind, ref FROM xp ORDER BY id", []).unwrap();
        assert_eq!(
            (refs[0]["kind"].as_str(), refs[0]["ref"].as_str()),
            (Some("phase"), Some(format!("phase:{k}:spec").as_str()))
        );
        let clears: i64 = c
            .query_row("SELECT count(*) FROM round_signals WHERE kind='clear' AND boss=?", [&k], |r| r.get(0))
            .unwrap();
        assert_eq!(clears, 2);
    }

    #[test]
    fn delete_cleans_up_and_spares_fighting_tickets() {
        let (_d, c) = temp_db();
        let a = create(&c, NewTicket { project: Some("P".into()), ..new("r", "a") }).unwrap();
        let b = create(&c, NewTicket { blocked_by: Some(a.clone()), ..new("r", "b") }).unwrap();
        add_link(&c, &a, "file", "x", "x", "", "").unwrap();
        assert_eq!(list(&c, Some("P")).unwrap().len(), 1);
        assert_eq!(list(&c, None).unwrap().len(), 2);
        delete(&c, &a).unwrap();
        assert!(find(&c, &a).unwrap().is_none());
        assert!(events(&c, &a).unwrap().is_empty() && links(&c, &a).unwrap().is_empty());
        assert_eq!(get(&c, &b).unwrap().blocked_by, None);
        c.execute("INSERT INTO fights(id,created) VALUES(1,'t')", []).unwrap();
        c.execute("INSERT INTO bosses(fight,ticket,joined) VALUES(1,?,'t')", [&b]).unwrap();
        assert!(delete(&c, &b).unwrap_err().to_string().contains("in a fight"));
        c.execute("UPDATE fights SET ended='t'", []).unwrap();
        delete(&c, &b).unwrap();
        assert!(delete(&c, &b).is_err());
    }

    fn git_in(dir: &Path, args: &[&str]) {
        let ok = std::process::Command::new("git")
            .args(["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"])
            .args(args)
            .current_dir(dir)
            .output()
            .unwrap()
            .status
            .success();
        assert!(ok, "git {args:?}");
    }

    #[test]
    fn claim_and_close_record_branch_and_commits() {
        let (d, c) = temp_db();
        let repo = d.path().join("proj");
        std::fs::create_dir_all(&repo).unwrap();
        git_in(&repo, &["init", "-q", "-b", "main"]);
        git_in(&repo, &["commit", "-q", "--allow-empty", "-m", "base"]);
        let cwd = repo.to_string_lossy().to_string();
        let head = git(&cwd, &["rev-parse", "HEAD"]);
        git_in(&repo, &["checkout", "-q", "-b", "feat/x"]);
        git_in(&repo, &["commit", "-q", "--allow-empty", "-m", "did the thing"]);
        c.execute("INSERT INTO sessions(id,repo,cwd,head_start) VALUES('s1','proj',?,?)", params![cwd, head]).unwrap();
        let k = create(&c, new("proj", "t")).unwrap();
        claim(&c, &k, "s1").unwrap();
        let t = get(&c, &k).unwrap();
        assert_eq!((t.status.as_str(), t.session.as_deref()), ("doing", Some("s1")));
        close(&c, &k, Some("s1"), "all done").unwrap();
        assert_eq!(get(&c, &k).unwrap().status, "done");
        let text = events(&c, &k).unwrap().last().unwrap()["text"].as_str().unwrap().to_string();
        assert!(
            text.contains("all done") && text.contains("branch: feat/x") && text.contains("did the thing"),
            "{text}"
        );
        assert!(!text.contains("base"));
    }

    #[test]
    fn worktrees_resolve_to_main_repo() {
        let (d, c) = temp_db();
        let repo = d.path().join("mainrepo");
        std::fs::create_dir_all(&repo).unwrap();
        git_in(&repo, &["init", "-q", "-b", "main"]);
        git_in(&repo, &["commit", "-q", "--allow-empty", "-m", "base"]);
        let wt = d.path().join("wt");
        git_in(&repo, &["worktree", "add", "-q", wt.to_str().unwrap(), "-b", "wtb"]);
        assert_eq!(repo_at(&c, wt.to_str().unwrap()).unwrap(), "mainrepo");
        let p = repo_path(&c, "mainrepo").unwrap().unwrap();
        assert!(p.ends_with("mainrepo"));
    }
}
