//! Projects group tickets across repos; they carry a Palaver link and default service panes.
use crate::tickets::{self, Ticket};
use anyhow::{anyhow, bail, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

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

pub fn list(conn: &Connection) -> Result<Vec<Value>> {
    crate::db::rows(
        conn,
        "SELECT p.name, p.palaver,
           (SELECT count(*) FROM tickets i WHERE i.project=p.name) tickets,
           (SELECT count(*) FROM tickets i WHERE i.project=p.name AND i.status IN ('todo','backlog')) planned,
           (SELECT count(*) FROM tickets i WHERE i.project=p.name AND i.status='doing') doing,
           (SELECT count(*) FROM tickets i WHERE i.project=p.name AND i.status='done') done
         FROM projects p ORDER BY name",
        [],
    )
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
            "SELECT repo FROM tickets WHERE project=? GROUP BY repo ORDER BY count(*) DESC LIMIT 1",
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
/// The colour of "Internal", the synthetic client of cockpit tickets whose project has none.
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
            })
            .collect();
        sort_planned(&mut v);
        assert_eq!(v.iter().map(|t| t.key.as_str()).collect::<Vec<_>>(), ["K-2", "K-0", "K-1"]);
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
}
