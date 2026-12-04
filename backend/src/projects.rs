//! Projects group tickets across repos; they carry a Palaver link and default service panes.
use crate::tickets::{self, Ticket};
use anyhow::{anyhow, bail, Result};
use chrono::NaiveDate;
use rusqlite::types::Value as Sql;
use rusqlite::{params, params_from_iter, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Service {
    pub name: String,
    pub cmd: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
}

pub fn exists(conn: &Connection, name: &str) -> Result<bool> {
    Ok(conn.query_row("SELECT 1 FROM projects WHERE name=?", [name], |_| Ok(())).optional()?.is_some())
}

/// The branch a repo ships into.
// ponytail: `origin/HEAD` as last fetched, else whatever the main checkout has out; a repo with neither is
// assumed to use `main`. Add a per-project setting if that guess is ever wrong.
pub fn default_branch(repo_path: &str) -> String {
    let head = crate::util::git(repo_path, &["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]);
    let name = match head.strip_prefix("origin/") {
        Some(b) => b.to_string(),
        None => crate::util::git(repo_path, &["branch", "--show-current"]),
    };
    if name.is_empty() {
        "main".into()
    } else {
        name
    }
}

pub fn list(conn: &Connection) -> Result<Vec<Value>> {
    let mut rows = crate::db::rows(
        conn,
        "SELECT p.name, p.palaver, p.repo, (SELECT path FROM repos WHERE name = p.repo) repo_path,
           p.ship_mode, p.after_ship,
           (SELECT count(*) FROM tickets i WHERE i.project=p.name) tickets,
           (SELECT count(*) FROM tickets i WHERE i.project=p.name AND i.status IN ('todo','backlog')) planned,
           (SELECT count(*) FROM tickets i WHERE i.project=p.name AND i.status='doing') doing,
           (SELECT count(*) FROM tickets i WHERE i.project=p.name AND i.status='done') done
         FROM projects p ORDER BY name",
        [],
    )?;
    for r in &mut rows {
        r["default_branch"] = r["repo_path"].as_str().map_or(Value::Null, |p| default_branch(p).into());
    }
    Ok(rows)
}

/// The project a repo belongs to: the one whose home repo it is, else the one most of the repo's tickets are in,
/// else one named like the repo.
pub fn of_repo(conn: &Connection, repo: &str) -> Result<Option<String>> {
    Ok(conn.query_row(
        "SELECT COALESCE((SELECT name FROM projects WHERE repo=?1),
                         (SELECT project FROM tickets WHERE repo=?1 AND project IS NOT NULL GROUP BY project ORDER BY count(*) DESC LIMIT 1),
                         (SELECT name FROM projects WHERE name=?1))",
        [repo],
        |r| r.get(0),
    )?)
}

/// Sets how a project ships (`local` or `pr`; None = local) and the command run on the default branch after a
/// local ship (None or empty clears it).
pub fn set_ship(conn: &Connection, project: &str, mode: Option<&str>, after_ship: Option<&str>) -> Result<()> {
    if !matches!(mode, None | Some("local" | "pr")) {
        bail!("ship_mode must be local, pr or null");
    }
    if !exists(conn, project)? {
        return Err(crate::util::NotFound(format!("no project {project}")).into());
    }
    conn.execute(
        "UPDATE projects SET ship_mode=?, after_ship=? WHERE name=?",
        params![mode, after_ship.filter(|a| !a.trim().is_empty()), project],
    )?;
    Ok(())
}

pub fn ship_of(conn: &Connection, project: &str) -> Result<(Option<String>, Option<String>)> {
    Ok(conn
        .query_row("SELECT ship_mode, after_ship FROM projects WHERE name=?", [project], |r| Ok((r.get(0)?, r.get(1)?)))
        .optional()?
        .unwrap_or_default())
}

pub fn link_palaver(conn: &Connection, project: &str, palaver: &str) -> Result<()> {
    conn.execute(
        "INSERT INTO projects(name, palaver) VALUES(?,?) ON CONFLICT(name) DO UPDATE SET palaver=excluded.palaver",
        params![project, palaver],
    )?;
    Ok(())
}

pub fn palaver_of(conn: &Connection, project: &str) -> Result<Option<String>> {
    Ok(conn.query_row("SELECT palaver FROM projects WHERE name=?", [project], |r| r.get(0)).optional()?.flatten())
}

pub fn set_services(conn: &Connection, project: &str, services: &[Service]) -> Result<()> {
    conn.execute(
        "INSERT INTO projects(name, services) VALUES(?,?) ON CONFLICT(name) DO UPDATE SET services=excluded.services",
        params![project, serde_json::to_string(services)?],
    )?;
    Ok(())
}

pub fn services(conn: &Connection, project: &str) -> Result<Vec<Service>> {
    let raw: Option<String> =
        conn.query_row("SELECT services FROM projects WHERE name=?", [project], |r| r.get(0)).optional()?.flatten();
    Ok(raw.map(|s| serde_json::from_str(&s)).transpose()?.unwrap_or_default())
}

/// The repo holding most of the project's tickets.
/// The repo new tickets of a project go to: its home repo, else the repo most of its tickets are in,
/// else a known repo with the project's name.
pub fn main_repo(conn: &Connection, project: &str) -> Result<Option<String>> {
    let home: Option<String> =
        conn.query_row("SELECT repo FROM projects WHERE name=?", [project], |r| r.get(0)).optional()?.flatten();
    if home.is_some() {
        return Ok(home);
    }
    let most: Option<String> = conn
        .query_row(
            "SELECT repo FROM tickets WHERE project=? AND repo<>'' GROUP BY repo ORDER BY count(*) DESC LIMIT 1",
            [project],
            |r| r.get(0),
        )
        .optional()?;
    if most.is_some() {
        return Ok(most);
    }
    Ok(conn.query_row("SELECT name FROM repos WHERE name=?", [project], |r| r.get(0)).optional()?)
}

pub fn set_repo(conn: &Connection, project: &str, repo: &str) -> Result<()> {
    conn.execute(
        "INSERT INTO projects(name, repo) VALUES(?,?) ON CONFLICT(name) DO UPDATE SET repo=excluded.repo",
        params![project, repo],
    )?;
    Ok(())
}

fn name_arg(name: &str) -> Result<&str> {
    let n = name.trim();
    if n.is_empty() {
        bail!("project name required");
    }
    Ok(n)
}

/// Creates an empty project; `repo` is where its new tickets go. Returns the trimmed name.
pub fn create(conn: &Connection, name: &str, repo: Option<&str>) -> Result<String> {
    let name = name_arg(name)?;
    if exists(conn, name)? {
        bail!("project {name} already exists");
    }
    conn.execute("INSERT INTO projects(name, repo) VALUES(?,?)", params![name, repo])?;
    Ok(name.to_string())
}

/// Renames a project; its tickets follow. Refuses a name that is taken (no merge).
pub fn rename(conn: &Connection, old: &str, new: &str) -> Result<String> {
    let new = name_arg(new)?;
    let tx = conn.unchecked_transaction()?;
    if !exists(&tx, old)? {
        return Err(crate::util::NotFound(format!("no project {old}")).into());
    }
    if exists(&tx, new)? {
        bail!("project {new} already exists");
    }
    tx.execute("UPDATE projects SET name=? WHERE name=?", params![new, old])?;
    tx.execute("UPDATE tickets SET project=? WHERE project=?", params![new, old])?;
    tx.commit()?;
    Ok(new.to_string())
}

/// Deletes a project. Its tickets stay, without a project; returns how many lost it.
pub fn delete(conn: &Connection, name: &str) -> Result<usize> {
    let tx = conn.unchecked_transaction()?;
    if !exists(&tx, name)? {
        return Err(crate::util::NotFound(format!("no project {name}")).into());
    }
    let n = tx.execute("UPDATE tickets SET project=NULL WHERE project=?", [name])?;
    tx.execute("DELETE FROM projects WHERE name=?", [name])?;
    tx.commit()?;
    Ok(n)
}

/// Files a project under an account (client); an empty account clears it. The account is created when new.
/// Colours handed to clients that have none: distinct neon hues, used in this order.
pub const ACCOUNT_PALETTE: [&str; 10] =
    ["#33d9ff", "#ff8c26", "#4dff80", "#bf66ff", "#ff59b3", "#4da6ff", "#26d9a6", "#ff5a5a", "#b3bfd9", "#e6e64d"];
/// The colour of "Internal", the synthetic client of ADHDev tickets whose project has none.
pub const INTERNAL_COLOR: &str = "#ffe64d";

/// Creates the client if it is missing and gives it a colour.
pub fn ensure_account(conn: &Connection, name: &str) -> Result<()> {
    conn.execute("INSERT OR IGNORE INTO accounts(name) VALUES(?)", [name])?;
    fill_account_colors(conn)
}

/// Gives every client without a colour, by name, the next palette colour no client uses yet; once all are
/// taken it cycles. Idempotent: clients that have a colour keep it.
pub fn fill_account_colors(conn: &Connection) -> Result<()> {
    let missing: Vec<String> = conn
        .prepare("SELECT name FROM accounts WHERE color IS NULL ORDER BY name")?
        .query_map([], |r| r.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    if missing.is_empty() {
        return Ok(());
    }
    let used: std::collections::HashSet<String> = conn
        .prepare("SELECT lower(color) FROM accounts WHERE color IS NOT NULL")?
        .query_map([], |r| r.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    let mut free = ACCOUNT_PALETTE.iter().filter(|c| !used.contains(**c));
    for (i, name) in missing.iter().enumerate() {
        let color = free.next().copied().unwrap_or(ACCOUNT_PALETTE[i % ACCOUNT_PALETTE.len()]);
        conn.execute("UPDATE accounts SET color=? WHERE name=?", params![color, name])?;
    }
    Ok(())
}

pub fn set_account(conn: &Connection, project: &str, account: &str) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    if !exists(&tx, project)? {
        return Err(crate::util::NotFound(format!("no project {project}")).into());
    }
    let account = Some(account.trim()).filter(|a| !a.is_empty());
    if let Some(a) = account {
        ensure_account(&tx, a)?;
    }
    tx.execute("UPDATE projects SET account=? WHERE name=?", params![account, project])?;
    Ok(tx.commit()?)
}

// Settings of accounts and board projects: typed columns, only the whitelisted ones can be written. On a board
// project a NULL value means "inherit from the account".

enum Kind {
    Text,
    Pick(&'static [&'static str]),
    Date,
    Days,
    Color,
}
use Kind::*;

const STATUS: &[&str] = &["active", "paused", "closed"];
const JIRA_MODE: &[&str] = &["ingest", "daemon", "off"];
const DUE_EDITS: &[&str] = &["write_back", "override", "local_only"];
const ARCHIVE_DAYS: [i64; 3] = [1, 7, 30];
const DEFAULT_ARCHIVE_DAYS: i64 = 7;

const ACCOUNT_FIELDS: &[(&str, Kind)] = &[
    ("display_name", Text),
    ("color", Color),
    ("kind", Pick(&["employer", "client", "personal"])),
    ("status", Pick(STATUS)),
    ("description", Text),
    ("contacts", Text),
    ("palaver", Text),
    ("notion_client", Text),
    ("jira_mode", Pick(JIRA_MODE)),
    ("jira_site", Text),
    ("due_edits", Pick(DUE_EDITS)),
    ("archive_days", Days),
    ("default_repo", Text),
];

const PROJECT_FIELDS: &[(&str, Kind)] = &[
    ("description", Text),
    ("status", Pick(STATUS)),
    ("start", Date),
    ("end_date", Date),
    ("tags", Text),
    ("contacts", Text),
    ("palaver", Text),
    ("notion_project", Text),
    ("repo", Text),
    ("jira_mode", Pick(JIRA_MODE)),
    ("jql", Text),
    ("due_edits", Pick(DUE_EDITS)),
    ("archive_days", Days),
    ("import_target", Text),
];

/// Validates one value for its column; null and an empty string clear it.
fn column_value(field: &str, kind: &Kind, v: &Value) -> Result<Sql> {
    if v.is_null() {
        return Ok(Sql::Null);
    }
    if let Days = kind {
        let d = v.as_i64().filter(|d| ARCHIVE_DAYS.contains(d));
        return d.map(Sql::Integer).ok_or_else(|| anyhow!("{field} must be 1, 7 or 30"));
    }
    let s = v.as_str().ok_or_else(|| anyhow!("{field} must be a string"))?.trim();
    if s.is_empty() {
        return Ok(Sql::Null);
    }
    match kind {
        Pick(opts) if !opts.contains(&s) => bail!("{field} must be one of {}", opts.join("|")),
        Date if s.len() != 10 || s.parse::<NaiveDate>().is_err() => bail!("{field} must be YYYY-MM-DD"),
        Color => match ACCOUNT_PALETTE.iter().find(|c| c.eq_ignore_ascii_case(s)) {
            Some(c) => return Ok(Sql::Text(c.to_string())),
            None => bail!("{field} must be one of the account palette colours"),
        },
        _ => {}
    }
    Ok(Sql::Text(s.to_string()))
}

fn apply(
    conn: &Connection,
    table: &str,
    key_sql: &str,
    key: &[&str],
    allowed: &[(&str, Kind)],
    m: &Map<String, Value>,
) -> Result<()> {
    let (mut sets, mut vals) = (vec![], vec![]);
    for (k, v) in m {
        let (_, kind) = allowed.iter().find(|(f, _)| f == k).ok_or_else(|| anyhow!("unknown field {k}"))?;
        sets.push(format!("\"{k}\"=?")); // k is whitelisted
        vals.push(column_value(k, kind, v)?);
    }
    if !sets.is_empty() {
        vals.extend(key.iter().map(|k| Sql::Text(k.to_string())));
        conn.execute(&format!("UPDATE {table} SET {} WHERE {key_sql}", sets.join(",")), params_from_iter(vals))?;
    }
    Ok(())
}

/// A settings row as the board shows it: every setting key, null when unset (a board project: inherited).
fn settings_json(allowed: &[(&str, Kind)], skip: &[&str], row: Option<&Value>) -> Value {
    allowed
        .iter()
        .filter(|(k, _)| !skip.contains(k))
        .map(|(k, _)| (k.to_string(), row.map_or(Value::Null, |r| r[k].clone())))
        .collect::<Map<_, _>>()
        .into()
}

/// The `settings` of an account row (`SELECT *`), without its display name and colour.
pub fn account_settings(row: Option<&Value>) -> Value {
    settings_json(ACCOUNT_FIELDS, &["display_name", "color"], row)
}

/// The `settings` of a board-project row (`SELECT *`).
pub fn project_settings(row: Option<&Value>) -> Value {
    settings_json(PROJECT_FIELDS, &[], row)
}

fn update_account_in(conn: &Connection, name: &str, fields: &Map<String, Value>) -> Result<()> {
    let known: bool = conn.query_row("SELECT EXISTS(SELECT 1 FROM accounts WHERE name=?)", [name], |r| r.get(0))?;
    if !known {
        return Err(crate::util::NotFound(format!("no account {name}")).into());
    }
    apply(conn, "accounts", "name=?", &[name], ACCOUNT_FIELDS, fields)
}

/// Writes account settings; `null` clears one. An unknown field or value rejects the whole call.
pub fn update_account(conn: &Connection, name: &str, fields: &Map<String, Value>) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    update_account_in(&tx, name, fields)?;
    Ok(tx.commit()?)
}

/// Writes board-project settings (the row is created on the first write), and, in the same transaction, the
/// account's own `account_fields` (the flat mode of an account with a single project).
pub fn update_board_project(
    conn: &Connection,
    account: &str,
    name: &str,
    fields: &Map<String, Value>,
    account_fields: Option<&Map<String, Value>>,
) -> Result<()> {
    let tx = conn.unchecked_transaction()?;
    update_account_in(&tx, account, account_fields.unwrap_or(&Map::new()))?;
    tx.execute("INSERT OR IGNORE INTO board_projects(account, name) VALUES(?,?)", [account, name])?;
    apply(&tx, "board_projects", "account=? AND name=?", &[account, name], PROJECT_FIELDS, fields)?;
    Ok(tx.commit()?)
}

fn setting<T: rusqlite::types::FromSql>(
    conn: &Connection,
    col: &str,
    account: &str,
    project: &str,
) -> Result<Option<T>> {
    // col is a literal of this file
    let p: Option<T> = conn
        .query_row(&format!("SELECT {col} FROM board_projects WHERE account=? AND name=?"), [account, project], |r| {
            r.get(0)
        })
        .optional()?
        .flatten();
    if p.is_some() {
        return Ok(p);
    }
    Ok(conn
        .query_row(&format!("SELECT {col} FROM accounts WHERE name=?"), [account], |r| r.get(0))
        .optional()?
        .flatten())
}

/// How due-date changes of an item are handled: the project's `due_edits`, else the account's, else write_back.
pub fn due_mode(conn: &Connection, account: &str, project: &str) -> Result<String> {
    Ok(setting(conn, "due_edits", account, project)?.unwrap_or_else(|| "write_back".into()))
}

/// Days a done item stays on the board: the project's `archive_days`, else the account's, else 7.
pub fn archive_days(conn: &Connection, account: &str, project: &str) -> Result<i64> {
    Ok(setting(conn, "archive_days", account, project)?.unwrap_or(DEFAULT_ARCHIVE_DAYS))
}

/// Planned tickets by cluster (A-Z, unclustered last), then rank.
pub fn sort_planned(v: &mut [Ticket]) {
    v.sort_by(|a, b| {
        a.cluster
            .is_none()
            .cmp(&b.cluster.is_none())
            .then_with(|| a.cluster.cmp(&b.cluster))
            .then_with(|| a.rank.total_cmp(&b.rank))
    });
}

/// Planned tickets grouped by cluster, in progress, recently done, live sessions, known clusters.
/// `live_sessions` comes from the summary so the session view stays in one place.
pub fn overview(conn: &Connection, project: &str, live_sessions: &[Value]) -> Result<Value> {
    let proj = crate::db::rows(conn, "SELECT * FROM projects WHERE name=?", [project])?
        .into_iter()
        .next()
        .ok_or_else(|| anyhow!("no project {project}"))?;
    let all: Vec<Ticket> = tickets::all(conn)?.into_iter().filter(|t| t.project.as_deref() == Some(project)).collect();
    let mut todo: Vec<Ticket> = all.iter().filter(|t| t.status == "todo" || t.status == "backlog").cloned().collect();
    sort_planned(&mut todo);
    let doing: Vec<&Ticket> = all.iter().filter(|t| t.status == "doing").collect();
    let mut done: Vec<&Ticket> = all.iter().filter(|t| t.status == "done").collect();
    done.sort_by(|a, b| b.updated.cmp(&a.updated));
    done.truncate(20);
    let mut clusters: Vec<&str> = all.iter().filter_map(|t| t.cluster.as_deref()).collect();
    clusters.sort();
    clusters.dedup();
    Ok(json!({
        "project": proj,
        "todo": todo,
        "doing": doing,
        "done": done,
        "sessions": live_sessions.iter().filter(|s| s["project"] == project).collect::<Vec<_>>(),
        "clusters": clusters,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::temp_db;
    use crate::tickets::{create as create_ticket, update, NewTicket};

    fn nt(title: &str, project: &str) -> NewTicket {
        NewTicket { repo: "r".into(), title: title.into(), project: Some(project.into()), ..Default::default() }
    }

    #[test]
    fn overview_clusters_with_unsorted_last() {
        let (_d, c) = temp_db();
        let a = create_ticket(&c, nt("a", "P")).unwrap();
        let b = create_ticket(&c, nt("b", "P")).unwrap();
        let d = create_ticket(&c, nt("c", "P")).unwrap();
        let e = create_ticket(&c, nt("d", "P")).unwrap();
        create_ticket(&c, nt("other", "Q")).unwrap();
        let set = |k: &str, f: Value| update(&c, k, f.as_object().unwrap(), None).unwrap();
        set(&a, json!({"cluster": "zeta"}));
        set(&b, json!({"cluster": "alpha"}));
        set(&d, json!({"status": "doing"}));
        set(&e, json!({"status": "done"}));
        let o = overview(&c, "P", &[json!({"project":"P","key":"x"}), json!({"project":"Q"})]).unwrap();
        let todo: Vec<_> =
            o["todo"].as_array().unwrap().iter().map(|t| t["key"].as_str().unwrap().to_string()).collect();
        assert_eq!(todo, vec![b, a]);
        assert_eq!(o["clusters"], json!(["alpha", "zeta"]));
        assert_eq!(o["doing"].as_array().unwrap().len(), 1);
        assert_eq!(o["done"].as_array().unwrap().len(), 1);
        assert_eq!(o["sessions"].as_array().unwrap().len(), 1);
        assert!(overview(&c, "nope", &[]).is_err());
    }

    #[test]
    fn unclustered_tickets_sort_after_clustered() {
        let mut v: Vec<Ticket> = ["x", "", "a"]
            .iter()
            .enumerate()
            .map(|(i, cl)| Ticket {
                key: format!("K-{i}"),
                repo: "r".into(),
                title: String::new(),
                body: String::new(),
                status: "todo".into(),
                priority: 3,
                project: None,
                cluster: (!cl.is_empty()).then(|| cl.to_string()),
                blocked_by: None,
                session: None,
                rank: i as f64,
                created: String::new(),
                updated: String::new(),
                phase: None,
                ready: false,
                confirmed: false,
            })
            .collect();
        sort_planned(&mut v);
        assert_eq!(v.iter().map(|t| t.key.as_str()).collect::<Vec<_>>(), ["K-2", "K-0", "K-1"]);
    }

    #[test]
    fn of_repo_prefers_the_home_repo_then_most_tickets_then_the_name() {
        let (_d, c) = temp_db();
        assert_eq!(of_repo(&c, "app").unwrap(), None);
        tickets::ensure_project(&c, "app").unwrap();
        assert_eq!(of_repo(&c, "app").unwrap().as_deref(), Some("app"), "a project named like the repo");
        let mk = |project: &str| {
            let t = tickets::NewTicket {
                repo: "app".into(),
                title: "t".into(),
                project: Some(project.into()),
                ..Default::default()
            };
            tickets::create(&c, t).unwrap();
        };
        mk("A");
        mk("B");
        mk("B");
        assert_eq!(of_repo(&c, "app").unwrap().as_deref(), Some("B"), "most tickets beat the name");
        set_repo(&c, "A", "app").unwrap();
        assert_eq!(of_repo(&c, "app").unwrap().as_deref(), Some("A"), "the home repo wins");
    }

    #[test]
    fn ship_settings_roundtrip_and_show_in_the_list() {
        let (d, c) = temp_db();
        let repo = d.path().join("home");
        std::fs::create_dir_all(&repo).unwrap();
        std::process::Command::new("git").args(["init", "-q", "-b", "trunk"]).current_dir(&repo).output().unwrap();
        c.execute("INSERT INTO repos VALUES('home', ?)", [repo.to_str().unwrap()]).unwrap();
        create(&c, "P", Some("home")).unwrap();
        assert_eq!(ship_of(&c, "P").unwrap(), (None, None));
        set_ship(&c, "P", Some("pr"), Some("./install.sh")).unwrap();
        assert_eq!(ship_of(&c, "P").unwrap(), (Some("pr".into()), Some("./install.sh".into())));
        let p = &list(&c).unwrap()[0];
        assert_eq!(
            (p["repo"].as_str(), p["ship_mode"].as_str(), p["after_ship"].as_str(), p["default_branch"].as_str()),
            (Some("home"), Some("pr"), Some("./install.sh"), Some("trunk"))
        );
        assert_eq!(p["repo_path"], repo.to_str().unwrap());
        set_ship(&c, "P", None, Some(" ")).unwrap();
        assert_eq!(ship_of(&c, "P").unwrap(), (None, None));
        assert!(set_ship(&c, "P", Some("ftp"), None).is_err() && set_ship(&c, "nope", None, None).is_err());
    }

    #[test]
    fn services_and_palaver_link_roundtrip() {
        let (_d, c) = temp_db();
        let sv = vec![Service { name: "api".into(), cmd: "npm run api".into(), cwd: Some("server".into()) }];
        set_services(&c, "P", &sv).unwrap();
        link_palaver(&c, "P", "Palaver P").unwrap();
        assert_eq!(services(&c, "P").unwrap(), sv);
        assert_eq!(palaver_of(&c, "P").unwrap().as_deref(), Some("Palaver P"));
        assert!(services(&c, "none").unwrap().is_empty());
        let l = list(&c).unwrap();
        assert_eq!(l[0]["palaver"], "Palaver P");
    }

    #[test]
    fn rename_moves_tickets_and_refuses_a_taken_name() {
        let (_d, c) = temp_db();
        let k = create_ticket(&c, nt("a", "Old")).unwrap();
        assert_eq!(create(&c, " Other ", Some("r")).unwrap(), "Other");
        assert!(create(&c, "Other", None).is_err() && create(&c, "  ", None).is_err());
        assert!(rename(&c, "Old", "Other").unwrap_err().to_string().contains("already exists"));
        assert_eq!(rename(&c, "Old", "New").unwrap(), "New");
        assert_eq!(crate::tickets::get(&c, &k).unwrap().project.as_deref(), Some("New"));
        assert!(!exists(&c, "Old").unwrap());
        assert!(rename(&c, "Old", "X").unwrap_err().downcast_ref::<crate::util::NotFound>().is_some());
    }

    #[test]
    fn delete_keeps_tickets_without_a_project() {
        let (_d, c) = temp_db();
        let k = create_ticket(&c, nt("a", "P")).unwrap();
        create_ticket(&c, nt("b", "P")).unwrap();
        assert_eq!(delete(&c, "P").unwrap(), 2);
        assert!(!exists(&c, "P").unwrap());
        assert_eq!(crate::tickets::get(&c, &k).unwrap().project, None);
        assert!(delete(&c, "P").is_err());
    }

    #[test]
    fn clients_get_distinct_colours_once() {
        let (_d, c) = temp_db();
        c.execute("INSERT INTO accounts(name,color) VALUES('Kept','#33d9ff')", []).unwrap();
        c.execute("INSERT INTO accounts(name) VALUES('Zed')", []).unwrap();
        ensure_account(&c, "Alpha").unwrap();
        ensure_account(&c, "Alpha").unwrap();
        let color =
            |n: &str| c.query_row("SELECT color FROM accounts WHERE name=?", [n], |r| r.get::<_, String>(0)).unwrap();
        // the palette's first colour is taken by Kept; the others get the next free ones, by name
        assert_eq!(color("Kept"), "#33d9ff");
        assert_eq!(color("Alpha"), ACCOUNT_PALETTE[1]);
        assert_eq!(color("Zed"), ACCOUNT_PALETTE[2]);
        let n: i64 = c.query_row("SELECT count(*) FROM accounts", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 3);
    }

    fn m(v: Value) -> Map<String, Value> {
        v.as_object().unwrap().clone()
    }

    #[test]
    fn settings_reject_unknown_fields_and_bad_values() {
        let (_d, c) = temp_db();
        ensure_account(&c, "A").unwrap();
        for bad in [
            json!({"name": "x"}),
            json!({"kind": "boss"}),
            json!({"status": "done"}),
            json!({"jira_mode": "on"}),
            json!({"due_edits": "yes"}),
            json!({"archive_days": 3}),
            json!({"archive_days": "7"}),
            json!({"color": "#123456"}),
            json!({"description": 5}),
        ] {
            assert!(update_account(&c, "A", &m(bad.clone())).is_err(), "{bad}");
        }
        for bad in [
            json!({"start": "2026-13-01"}),
            json!({"end_date": "tomorrow"}),
            json!({"bogus": 1}),
            json!({"kind": "client"}),
        ] {
            assert!(update_board_project(&c, "A", "P", &m(bad.clone()), None).is_err(), "{bad}");
        }
        update_account(
            &c,
            "A",
            &m(json!({"kind": "client", "status": "paused", "archive_days": 30, "color": "#FF8C26"})),
        )
        .unwrap();
        update_board_project(&c, "A", "P", &m(json!({"start": "2026-12-01", "due_edits": "override"})), None).unwrap();
        let a = &crate::db::rows(&c, "SELECT * FROM accounts WHERE name='A'", []).unwrap()[0];
        assert_eq!(
            (&a["kind"], &a["status"], &a["archive_days"], &a["color"]),
            (&json!("client"), &json!("paused"), &json!(30), &json!("#ff8c26"))
        );
    }

    #[test]
    fn settings_of_an_unknown_account_are_not_found_and_null_clears() {
        let (_d, c) = temp_db();
        let nf = |e: anyhow::Error| e.downcast_ref::<crate::util::NotFound>().is_some();
        assert!(nf(update_account(&c, "Nope", &m(json!({"kind": "client"}))).unwrap_err()));
        assert!(nf(update_board_project(&c, "Nope", "P", &m(json!({})), None).unwrap_err()));
        ensure_account(&c, "A").unwrap();
        update_account(&c, "A", &m(json!({"description": " hi ", "due_edits": "override"}))).unwrap();
        let get = |col: &str| {
            c.query_row(&format!("SELECT {col} FROM accounts WHERE name='A'"), [], |r| r.get::<_, Option<String>>(0))
                .unwrap()
        };
        assert_eq!(get("description").as_deref(), Some("hi"));
        update_account(&c, "A", &m(json!({"description": null, "due_edits": ""}))).unwrap();
        assert_eq!((get("description"), get("due_edits")), (None, None));
    }

    #[test]
    fn account_fields_are_written_in_the_same_transaction() {
        let (_d, c) = temp_db();
        ensure_account(&c, "A").unwrap();
        update_board_project(&c, "A", "P", &m(json!({"description": "d"})), Some(&m(json!({"archive_days": 30}))))
            .unwrap();
        assert_eq!(archive_days(&c, "A", "P").unwrap(), 30);
        // a bad account field rolls the project write back, and so does a bad project field
        assert!(update_board_project(&c, "A", "Q", &m(json!({"description": "d"})), Some(&m(json!({"kind": "x"}))))
            .is_err());
        assert!(
            update_board_project(&c, "A", "R", &m(json!({"bogus": 1})), Some(&m(json!({"kind": "client"})))).is_err()
        );
        let n: i64 = c.query_row("SELECT count(*) FROM board_projects", [], |r| r.get(0)).unwrap();
        let kind: Option<String> = c.query_row("SELECT kind FROM accounts WHERE name='A'", [], |r| r.get(0)).unwrap();
        assert_eq!((n, kind), (1, None));
    }

    #[test]
    fn due_mode_and_archive_days_inherit_project_then_account_then_default() {
        let (_d, c) = temp_db();
        assert_eq!((due_mode(&c, "A", "P").unwrap().as_str(), archive_days(&c, "A", "P").unwrap()), ("write_back", 7));
        ensure_account(&c, "A").unwrap();
        update_account(&c, "A", &m(json!({"due_edits": "local_only", "archive_days": 1}))).unwrap();
        assert_eq!((due_mode(&c, "A", "P").unwrap().as_str(), archive_days(&c, "A", "P").unwrap()), ("local_only", 1));
        update_board_project(&c, "A", "P", &m(json!({"due_edits": "override", "archive_days": 30})), None).unwrap();
        assert_eq!((due_mode(&c, "A", "P").unwrap().as_str(), archive_days(&c, "A", "P").unwrap()), ("override", 30));
        assert_eq!(due_mode(&c, "A", "Other").unwrap(), "local_only");
        update_board_project(&c, "A", "P", &m(json!({"due_edits": null})), None).unwrap();
        assert_eq!(due_mode(&c, "A", "P").unwrap(), "local_only");
    }
}
