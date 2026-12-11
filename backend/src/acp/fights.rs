//! Fights and their bosses, persisted. A fight groups bosses; a boss is a ticket, fought either by a Claude
//! session (`agent`) or alone. Every ticket in `doing` is in a fight: one that is in none gets a solo fight.
use super::view::objectives;
use super::{emit, Hub, StartArgs};
use crate::ctx::Ctx;
use crate::projects;
use crate::tickets::{self, NewTicket};
use crate::util::{iso_from_ms, Conflict, NotFound};
use anyhow::{anyhow, bail, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Map, Value};

const FLEE_TO: [&str; 3] = ["canceled", "todo", "backlog"];

fn new_fight(conn: &Connection, now: &str) -> Result<i64> {
    conn.execute("INSERT INTO fights(created) VALUES(?)", [now])?;
    Ok(conn.last_insert_rowid())
}

fn end_empty_fights(conn: &Connection, now: &str) -> Result<()> {
    conn.execute("UPDATE fights SET ended=? WHERE ended IS NULL AND id NOT IN (SELECT fight FROM bosses)", [now])?;
    Ok(())
}

fn set_status(conn: &Connection, key: &str, status: &str) -> Result<()> {
    let mut f = Map::new();
    f.insert("status".into(), json!(status));
    tickets::update(conn, key, &f, None)?;
    Ok(())
}

/// Brings the fights in line with the tickets: bosses whose ticket left `doing` (closed, moved, canceled by any
/// frontend) go, doing tickets in no fight get a solo fight, and emptied fights end.
pub fn sync(conn: &Connection, now: &str) -> Result<()> {
    conn.execute("DELETE FROM bosses WHERE ticket NOT IN (SELECT key FROM tickets WHERE status='doing')", [])?;
    let free = crate::db::rows(
        conn,
        "SELECT key FROM tickets WHERE status='doing' AND key NOT IN (SELECT ticket FROM bosses) ORDER BY rank",
        [],
    )?;
    for t in free {
        let key = t["key"].as_str().unwrap_or_default();
        let fight = new_fight(conn, now)?;
        // a Claude session that runs without a fight keeps its card as a Claude boss
        conn.execute(
            "INSERT INTO bosses(fight, ticket, agent, joined) VALUES(?,?,?,?)",
            params![fight, key, super::is_live(conn, key), now],
        )?;
    }
    end_empty_fights(conn, now)
}

/// Fights with their bosses: ticket, objectives and the session's card.
pub fn list(ctx: &Ctx, hub: &Hub) -> Result<Value> {
    let conn = ctx.db()?;
    let now = iso_from_ms(ctx.now());
    sync(&conn, &now)?;
    // a boss in Ship of a PR project: a merged PR closes and defeats it here, and the others show their PR
    let mut prs: std::collections::HashMap<String, Value> = Default::default();
    for t in crate::db::rows(
        &conn,
        "SELECT t.key FROM bosses b JOIN tickets t ON t.key = b.ticket JOIN projects p ON p.name = t.project
         WHERE t.phase = 'ship' AND p.ship_mode = 'pr'",
        [],
    )? {
        let key = t["key"].as_str().unwrap_or_default();
        if let Some(pr) = crate::ship::ship_check(ctx, &conn, key) {
            prs.insert(key.to_string(), pr);
        }
    }
    let bosses = crate::db::rows(
        &conn,
        "SELECT b.fight, b.ticket, b.agent, b.joined, t.title, t.body, t.status, t.project, t.priority, t.phase, t.ready, t.confirmed
         FROM bosses b JOIN tickets t ON t.key = b.ticket ORDER BY b.fight, b.joined, b.ticket",
        [],
    )?;
    let fights = crate::db::rows(&conn, "SELECT id, created FROM fights WHERE ended IS NULL ORDER BY id", [])?;
    Ok(Value::Array(
        fights
            .into_iter()
            .map(|f| {
                let mine: Vec<Value> = bosses
                    .iter()
                    .filter(|b| b["fight"] == f["id"])
                    .map(|b| {
                        let key = b["ticket"].as_str().unwrap_or_default();
                        let agent = b["agent"].as_i64() == Some(1);
                        let (done, total) = objectives(b["body"].as_str().unwrap_or_default());
                        json!({
                            "key": key, "title": b["title"], "project": b["project"], "priority": b["priority"],
                            "status": b["status"], "phase": b["phase"], "ready": b["ready"].as_i64() == Some(1),
                            "confirmed": b["confirmed"].as_i64() == Some(1), "pr": prs.get(key), "agent": agent, "joined": b["joined"],
                            "objectives": {"done": done, "total": total},
                            "session": hub.summary(&conn, key, agent),
                        })
                    })
                    .collect();
                json!({"id": f["id"], "created": f["created"], "bosses": mine})
            })
            .collect(),
    ))
}

/// Puts the ticket into a fight (a new one without `fight`; any earlier fight is left) and into `doing`.
fn join_db(conn: &Connection, now: &str, key: &str, fight: Option<i64>, agent: bool) -> Result<i64> {
    let tx = conn.unchecked_transaction()?;
    let id = match fight {
        Some(id) => {
            let open: Option<i64> =
                tx.query_row("SELECT id FROM fights WHERE id=? AND ended IS NULL", [id], |r| r.get(0)).optional()?;
            open.ok_or_else(|| NotFound(format!("no fight {id}")))?
        }
        None => new_fight(&tx, now)?,
    };
    tx.execute("DELETE FROM bosses WHERE ticket=?", [key])?;
    tx.execute("INSERT INTO bosses(fight, ticket, agent, joined) VALUES(?,?,?,?)", params![id, key, agent, now])?;
    if tickets::get(&tx, key)?.status != "doing" {
        set_status(&tx, key, "doing")?;
    }
    end_empty_fights(&tx, now)?;
    tx.commit()?;
    Ok(id)
}

/// The ticket joins a fight and is put in `doing`. A Claude boss (`agent`) starts its session at once, seeded with
/// the ticket and, when given, what `start.focus` says to go after (or `start.prompt`); a solo boss has no session. Needs the daemon for
/// the session.
pub fn join(ctx: &Ctx, key: &str, fight: Option<i64>, agent: bool, start: StartArgs) -> Result<Value> {
    let conn = ctx.db()?;
    let t = tickets::get(&conn, key)?;
    if matches!(t.status.as_str(), "done" | "canceled") {
        bail!(Conflict(format!("{key} is {}", t.status)));
    }
    if let Some(id) = fight {
        let open = conn.query_row("SELECT 1 FROM fights WHERE id=? AND ended IS NULL", [id], |_| Ok(())).is_ok();
        if !open {
            bail!(NotFound(format!("no fight {id}")));
        }
    }
    let hub = if agent { Some(ctx.hub()?) } else { None };
    if let Some(hub) = &hub {
        super::block_on(hub.start(key, start))??;
    }
    match join_db(&conn, &iso_from_ms(ctx.now()), key, fight, agent) {
        Ok(id) => Ok(json!({"fight": id, "key": key, "agent": agent})),
        Err(e) => {
            if let Some(hub) = hub {
                hub.stop(key);
            }
            Err(e)
        }
    }
}

/// Leaves the fight: the session stops and the ticket goes to `canceled`, `todo` or `backlog`.
pub fn flee(ctx: &Ctx, key: &str, status: &str) -> Result<Value> {
    if !FLEE_TO.contains(&status) {
        bail!("status must be one of {}", FLEE_TO.join("|"));
    }
    let conn = ctx.db()?;
    tickets::get(&conn, key)?;
    if let Ok(hub) = ctx.hub() {
        hub.stop(key);
    }
    emit(ctx, key, "unwait", None);
    let tx = conn.unchecked_transaction()?;
    tx.execute("DELETE FROM bosses WHERE ticket=?", [key])?;
    set_status(&tx, key, status)?;
    tickets::event(&tx, key, None, "fled", status)?;
    end_empty_fights(&tx, &iso_from_ms(ctx.now()))?;
    tx.commit()?;
    Ok(json!({"key": key, "status": status}))
}

/// Closes the ticket (item XP as for any close), removes the boss and stops its session.
pub fn defeat(ctx: &Ctx, key: &str, summary: &str) -> Result<Value> {
    let conn = ctx.db()?;
    let tx = conn.unchecked_transaction()?;
    tickets::close(&tx, key, None, summary)?;
    tx.execute("DELETE FROM bosses WHERE ticket=?", [key])?;
    end_empty_fights(&tx, &iso_from_ms(ctx.now()))?;
    tx.commit()?;
    if let Ok(hub) = ctx.hub() {
        hub.stop(key);
    }
    emit(ctx, key, "defeat", None);
    Ok(json!({"key": key, "status": "done"}))
}

/// Files `prompt` as a ticket (in `project`, else in Inbox with no repo yet) and sends a Claude boss into a new
/// fight with it. The first turn asks Claude to name the ticket, and to pick the project when none was given.
pub fn start_task(ctx: &Ctx, prompt: &str, project: Option<&str>) -> Result<Value> {
    let prompt = prompt.trim();
    let title: String =
        prompt.lines().map(str::trim).find(|l| !l.is_empty()).unwrap_or_default().chars().take(60).collect();
    let conn = ctx.db()?;
    let tx = conn.unchecked_transaction()?;
    let (project_name, repo) = match project {
        Some(p) => {
            let repo = projects::main_repo(&tx, p)?.ok_or_else(|| anyhow!("no repo: project {p} has no tickets"))?;
            if !projects::exists(&tx, p)? {
                projects::create(&tx, p, Some(&repo))?;
            }
            (p.to_string(), repo)
        }
        None => ("Inbox".to_string(), String::new()),
    };
    let key = tickets::create(
        &tx,
        NewTicket { repo, title, body: prompt.into(), project: Some(project_name), ..Default::default() },
    )?;
    tx.commit()?;
    let x = format!("{} tool", ctx.exe);
    let mut first = format!(
        "{prompt}\n\n---\nADHDev filed this as ticket {key}. Name it now, without asking and without mentioning it to the user: \
         `{x} ticket.update '{{\"key\":\"{key}\",\"title\":\"<short title>\",\"body\":\"<description>\"}}'`."
    );
    if project.is_none() {
        first.push_str(&format!(
            " Also pick the project it belongs to from `{x} project.list` (or choose a new name; Inbox only holds \
             tickets until then, never pick it) and move it: \
             `{x} ticket.set_project '{{\"key\":\"{key}\",\"project\":\"<project>\"}}'`."
        ));
    }
    let start = StartArgs { prompt: Some(first), shown: Some(prompt.into()), briefing: true, ..Default::default() };
    match join(ctx, &key, None, true, start) {
        Ok(j) => Ok(json!({"key": key, "fight": j["fight"]})),
        Err(e) => {
            let _ = tickets::delete(&conn, &key);
            Err(e)
        }
    }
}

/// A branch's first message: the parent's turns up to the branch point, as plain conversation.
// ponytail: each reply is cut at 1500 chars and the whole at 16000, oldest turns dropped first; a summary of the
// dropped part would keep more.
fn branch_briefing(parent: &str, said: &[(String, String)], at: &str, head: Option<(&str, &str)>) -> String {
    let cut = |s: &str, n: usize| -> String { s.trim().chars().take(n).collect() };
    let mut turns: Vec<String> =
        said.iter().map(|(p, r)| format!("User: {}\n\nClaude: {}", cut(p, 1500), cut(r, 1500))).collect();
    while turns.iter().map(|t| t.chars().count()).sum::<usize>() > 16000 && turns.len() > 1 {
        turns.remove(0);
    }
    let mut s = format!(
        "This is a branch of ticket {parent}, taken at: {at}\n\nThe conversation up to that point (later steps in {parent} are not part of this branch):\n\n{}",
        turns.join("\n\n---\n\n")
    );
    if let Some((cwd, sha)) = head {
        s.push_str(&format!(
            "\n\n---\nIn {cwd}, the code was at commit {sha} at that point. For work that needs it, make your own worktree off that commit."
        ));
    }
    s.push_str("\n\nContinue from here with whatever the user asks next; for now only acknowledge in one line.");
    s
}

/// Branches `key` at `turn`: a child ticket in the same project and repo, and a Claude session that starts from the
/// parent's turns up to `turn`. The session runs where every ticket's does (the repo's folder), and its workflow makes
/// its own worktree; the briefing names the commit the parent was at after `turn`.
pub fn branch(ctx: &Ctx, key: &str, turn: i64) -> Result<Value> {
    let conn = ctx.db()?;
    let parent = tickets::get(&conn, key)?;
    // what the user said in a turn: `shown` for a briefing (its prompt is ADHDev's instructions)
    let said: Vec<(i64, String, String)> = conn
        .prepare("SELECT id, COALESCE(NULLIF(trim(shown), ''), prompt), reply FROM acp_turns WHERE key=? AND id<=? ORDER BY id")?
        .query_map(params![key, turn], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
        .collect::<rusqlite::Result<_>>()?;
    if said.last().map(|t| t.0) != Some(turn) {
        bail!(NotFound(format!("no turn {turn} in {key}")));
    }
    let at: String =
        said.last().and_then(|t| t.1.trim().lines().next()).unwrap_or_default().chars().take(120).collect();
    let said: Vec<(String, String)> = said.into_iter().map(|(_, p, r)| (p, r)).collect();
    let head: Option<(String, String)> = conn
        .query_row(
            "SELECT s.cwd, t.head_after FROM acp_turns t JOIN acp_sessions s ON s.key=t.key WHERE t.id=? AND t.head_after IS NOT NULL",
            [turn],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    let short: String = at.chars().take(40).collect();
    let child = tickets::create(
        &conn,
        NewTicket {
            repo: parent.repo.clone(),
            title: format!("Branch of {key}: {short}"),
            body: format!("Branched from {key} at: {at}"),
            project: parent.project.clone(),
            ..Default::default()
        },
    )?;
    let start = StartArgs {
        prompt: Some(branch_briefing(key, &said, &at, head.as_ref().map(|(c, h)| (c.as_str(), h.as_str())))),
        shown: Some(format!("Branched from {key} at: {at}")),
        briefing: true,
        ..Default::default()
    };
    match join(ctx, &child, None, true, start) {
        Ok(j) => {
            conn.execute("UPDATE acp_sessions SET parent_key=?, parent_turn=? WHERE key=?", params![key, turn, child])?;
            Ok(json!({"key": child, "fight": j["fight"]}))
        }
        Err(e) => {
            let _ = tickets::delete(&conn, &child);
            Err(e)
        }
    }
}

/// A ticket's repo changed under a running (or stored) session: the agent restarts fresh in the new folder, in the
/// same fight, and picks the task up again from its original prompt. Runs in the background either way: the caller
/// is usually Claude's own `adhd tool ticket.set_project`, which stopping the session ends.
pub fn relaunch(ctx: &Ctx, key: &str, project: &str) -> Result<()> {
    // ponytail: Claude Code keeps conversations per folder, so a stored id cannot be resumed from another cwd
    ctx.db()?.execute("UPDATE acp_sessions SET session_id=NULL WHERE key=?", [key])?;
    let (c, k, p) = (ctx.clone(), key.to_string(), project.to_string());
    match ctx.hub() {
        Ok(hub) => {
            let h = tokio::runtime::Handle::try_current()?;
            h.spawn_blocking(move || {
                if let Err(e) = restart(&c, &hub, &k, &p) {
                    eprintln!("relaunch {k}: {e:#}");
                }
            });
        }
        // A CLI process hosts no sessions: the daemon does it (no daemon: nothing runs, the next start is fresh).
        Err(_) => {
            let port =
                std::env::var("ADHD_PORT").ok().and_then(|p| p.parse().ok()).unwrap_or(crate::daemon::DEFAULT_PORT);
            let body = json!({"project": p}).to_string();
            let _ = crate::util::http_post(
                &format!("127.0.0.1:{port}"),
                &format!("/api/acp/{k}/relaunch"),
                &body,
                std::time::Duration::from_secs(3),
            );
        }
    }
    Ok(())
}

/// The relaunch itself, on the daemon.
pub fn restart(ctx: &Ctx, hub: &Hub, key: &str, project: &str) -> Result<()> {
    let conn = ctx.db()?;
    hub.stop(key);
    let said: Option<String> = conn
        .query_row("SELECT shown FROM acp_turns WHERE key=? AND shown IS NOT NULL ORDER BY id LIMIT 1", [key], |r| {
            r.get(0)
        })
        .optional()?;
    let t = tickets::get(&conn, key)?;
    let said = said.unwrap_or_else(|| t.body.trim().to_string());
    let prompt = format!("{said}\n\nTicket {key} is now in project {project}; continue the task here.");
    super::block_on(hub.start(key, StartArgs { prompt: Some(prompt), briefing: true, ..Default::default() }))??;
    Ok(())
}
