//! Accounts and external items: ingest from a source (the Secretary job), mirroring an item as a local
//! ticket, and finishing or undoing items.
use crate::util::{iso_from_ms, ms_from_iso, Conflict, NotFound};
use crate::{projects, tickets, xp};
use anyhow::{anyhow, bail, Context, Result};
use chrono::NaiveDate;
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};

pub const STATUSES: [&str; 4] = ["todo", "doing", "waiting", "done"];

/// `source:ext_id`; ADHDev tickets are `adhd:KEY`.
pub fn split_ref(r: &str) -> Result<(&str, &str)> {
    let (s, e) =
        r.split_once(':').filter(|(s, e)| !s.is_empty() && !e.is_empty()).ok_or_else(|| anyhow!("bad ref {r}"))?;
    // the legacy `cockpit:KEY` refs of ADHDev tickets
    Ok((if s == "cockpit" { "adhd" } else { s }, e))
}

fn opt(v: &Value, k: &str) -> Result<Option<String>> {
    match &v[k] {
        Value::Null => Ok(None),
        Value::String(s) => Ok(Some(s.trim().to_string()).filter(|s| !s.is_empty())),
        _ => bail!("{k} must be a string"),
    }
}

fn req(v: &Value, k: &str) -> Result<String> {
    opt(v, k)?.ok_or_else(|| anyhow!("{k} required"))
}

/// Upserts `items` of `source` on `(source, ext_id)` in one transaction; one bad item rejects the batch.
/// Item fields: `ext_id`, `title` (required); `status` todo|doing|waiting|done (default todo), `account`, `project`,
/// `due` (YYYY-MM-DD…), `url`, `done_at` (ISO, only used for done items). The first `done_at` is kept. An
/// external item earns item XP once, at its `done_at`, when it turns done after ADHDev first saw it.
pub fn ingest(conn: &Connection, now_ms: i64, source: &str, items: &[Value]) -> Result<usize> {
    let source = source.trim();
    if source.is_empty() || source == "adhd" {
        bail!("source must be a name other than \"adhd\"");
    }
    let tx = conn.unchecked_transaction()?;
    for (i, it) in items.iter().enumerate() {
        upsert(&tx, now_ms, source, it).with_context(|| format!("item {i}"))?;
    }
    tx.commit()?;
    Ok(items.len())
}

fn upsert(conn: &Connection, now_ms: i64, source: &str, it: &Value) -> Result<()> {
    if !it.is_object() {
        bail!("item must be an object");
    }
    let (ext, title) = (req(it, "ext_id")?, req(it, "title")?);
    let status = opt(it, "status")?.unwrap_or_else(|| "todo".into());
    if !STATUSES.contains(&status.as_str()) {
        bail!("status must be one of {}", STATUSES.join("|"));
    }
    let due = opt(it, "due")?;
    if due.as_deref().is_some_and(|d| d.get(..10).and_then(|d| d.parse::<NaiveDate>().ok()).is_none()) {
        bail!("due must start with YYYY-MM-DD");
    }
    let done_at = match opt(it, "done_at")? {
        Some(d) if ms_from_iso(&d).is_none() => bail!("done_at must be an ISO timestamp"),
        d => d,
    };
    let account = opt(it, "account")?;
    let stored: Option<(String, Option<String>)> = conn
        .query_row("SELECT status, due FROM items WHERE source=? AND ext_id=?", params![source, ext], |r| {
            Ok((r.get(0)?, r.get(1)?))
        })
        .optional()?;
    let before = stored.as_ref().map(|s| s.0.clone());
    // a local change the source has not seen yet wins: keep the local status (and its done_at) until it is acked,
    // and the local due date while a `due` row is pending. `due_local` is not in the upsert: ingest never touches it.
    let status = match before.clone() {
        Some(b)
            if has_pending(conn, source, &ext, "done", "undo")?
                || has_pending(conn, source, &ext, "status", "status")? =>
        {
            b
        }
        _ => status,
    };
    let due = match stored {
        Some((_, d)) if has_pending(conn, source, &ext, "due", "due")? => d,
        _ => due,
    };
    let done_at = (status == "done").then(|| done_at.unwrap_or_else(|| iso_from_ms(now_ms)));
    conn.execute(
        "INSERT INTO items(source,ext_id,account,project,title,status,due,url,updated,done_at) VALUES(?,?,?,?,?,?,?,?,?,?)
         ON CONFLICT(source,ext_id) DO UPDATE SET account=excluded.account, project=excluded.project, title=excluded.title,
           status=excluded.status, due=excluded.due, url=excluded.url, updated=excluded.updated,
           done_at=COALESCE(items.done_at, excluded.done_at)",
        params![source, ext, account, opt(it, "project")?, title, status, due, opt(it, "url")?, iso_from_ms(now_ms), done_at],
    )?;
    if let Some(a) = account {
        crate::projects::ensure_account(conn, &a)?;
    }
    // an item that was already done when first seen was finished before ADHDev knew it: no XP
    if status == "done" && before.is_some_and(|b| b != "done") {
        // a mirrored item pays through its ticket
        let (ticket, first_done): (Option<String>, Option<String>) = conn.query_row(
            "SELECT ticket, done_at FROM items WHERE source=? AND ext_id=?",
            params![source, ext],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        if ticket.is_none() {
            xp::award_item(conn, &first_done.unwrap_or_default(), &format!("{source}:{ext}"), &title)?;
        }
    }
    Ok(())
}

// Outbox: local changes to external items that the Cowork job writes back to the source. Rows are written in the
// transaction of the change itself. `done` and `undo` of one item collapse: an opposite pending row is deleted
// instead of adding a new one (net effect on the source is nil), a repeat of the pending op is dropped. Other ops
// (`mirror`, `due`, `status`) never touch the `done`/`undo` rows.

/// A change of op `a` or `b` the source has not seen yet. For the status that is `done`/`undo`, for the due date `due`.
fn has_pending(conn: &Connection, source: &str, ext: &str, a: &str, b: &str) -> Result<bool> {
    Ok(conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM outbox WHERE source=? AND ext_id=? AND acked IS NULL AND op IN (?3,?4))",
        [source, ext, a, b],
        |r| r.get(0),
    )?)
}

fn push(conn: &Connection, at: &str, source: &str, ext: &str, op: &str, payload: Value) -> Result<()> {
    if matches!(op, "done" | "undo") {
        let last: Option<(i64, String)> = conn
            .query_row(
                "SELECT id, op FROM outbox WHERE source=? AND ext_id=? AND acked IS NULL AND op IN ('done','undo')
                 ORDER BY id DESC LIMIT 1",
                [source, ext],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        match last {
            Some((_, o)) if o == op => return Ok(()),
            Some((id, _)) => {
                conn.execute("DELETE FROM outbox WHERE id=?", [id])?;
                return Ok(());
            }
            None => {}
        }
    }
    conn.execute(
        "INSERT INTO outbox(source,ext_id,op,payload,at) VALUES(?,?,?,?,?)",
        params![source, ext, op, payload.to_string(), at],
    )?;
    Ok(())
}

/// `undo` carries the status the item had before the last `done` we recorded (`todo` when unknown).
fn push_undo(conn: &Connection, at: &str, source: &str, ext: &str) -> Result<()> {
    let prev: Option<String> = conn
        .query_row(
            "SELECT payload FROM outbox WHERE source=? AND ext_id=? AND op='done' ORDER BY id DESC LIMIT 1",
            [source, ext],
            |r| r.get(0),
        )
        .optional()?;
    let status = prev
        .and_then(|p| serde_json::from_str::<Value>(&p).ok())
        .and_then(|v| v["previous"].as_str().map(String::from))
        .filter(|s| s != "done")
        .unwrap_or_else(|| "todo".into());
    push(conn, at, source, ext, "undo", json!({"status": status}))
}

/// Called by `tickets::close` (`done`) and `tickets::reopen` (`undo`): every external item mirrored by the ticket
/// follows it, so closing from the TUI, the CLI or a Claude session reaches the source too.
pub fn outbox_ticket(conn: &Connection, key: &str, op: &str) -> Result<()> {
    let linked = crate::db::rows(conn, "SELECT source, ext_id, status FROM items WHERE ticket=?", [key])?;
    let at = crate::util::now_iso();
    for it in linked {
        let (s, e) = (it["source"].as_str().unwrap_or_default(), it["ext_id"].as_str().unwrap_or_default());
        match op {
            "done" => push(conn, &at, s, e, op, json!({"previous": it["status"]}))?,
            _ => push_undo(conn, &at, s, e)?,
        }
    }
    Ok(())
}

/// Unacked rows, oldest first, optionally of one source. `payload` is parsed JSON.
pub fn pending(conn: &Connection, source: Option<&str>) -> Result<Vec<Value>> {
    let mut v = crate::db::rows(
        conn,
        "SELECT id, source, ext_id, op, payload, at FROM outbox WHERE acked IS NULL AND (?1 IS NULL OR source=?1) ORDER BY id",
        [source],
    )?;
    for r in &mut v {
        r["payload"] = serde_json::from_str(r["payload"].as_str().unwrap_or("{}")).unwrap_or(Value::Null);
    }
    Ok(v)
}

/// Marks rows acked and returns how many were pending. Idempotent: acked and unknown ids are ignored.
pub fn ack(conn: &Connection, now_ms: i64, ids: &[i64]) -> Result<usize> {
    let tx = conn.unchecked_transaction()?;
    let mut n = 0;
    for id in ids {
        n += tx.execute("UPDATE outbox SET acked=? WHERE id=? AND acked IS NULL", params![iso_from_ms(now_ms), id])?;
    }
    tx.commit()?;
    Ok(n)
}

struct Item {
    title: String,
    due: Option<String>,
    url: Option<String>,
    status: String,
    ticket: Option<String>,
    account: Option<String>,
    project: Option<String>,
}

fn item(conn: &Connection, r: &str) -> Result<Item> {
    let (src, ext) = split_ref(r)?;
    conn.query_row(
        "SELECT title,due,url,status,ticket,account,project FROM items WHERE source=? AND ext_id=?",
        [src, ext],
        |x| {
            Ok(Item {
                title: x.get(0)?,
                due: x.get(1)?,
                url: x.get(2)?,
                status: x.get(3)?,
                ticket: x.get(4)?,
                account: x.get(5)?,
                project: x.get(6)?,
            })
        },
    )
    .optional()?
    .ok_or_else(|| NotFound(format!("no item {r}")).into())
}

/// The item's ticket when it still exists.
fn linked(conn: &Connection, it: &Item) -> Result<Option<tickets::Ticket>> {
    it.ticket.as_deref().map_or(Ok(None), |k| tickets::find(conn, k))
}

/// Mirrors an external item as a ticket in `project`, linked both ways, in one transaction. Idempotent: an item
/// that already has a ticket returns it. `repo` defaults to the project's repo.
pub fn mirror(conn: &Connection, r: &str, project: &str, repo: Option<&str>) -> Result<String> {
    let tx = conn.unchecked_transaction()?;
    let key = mirror_in(&tx, r, project, repo)?;
    tx.commit()?;
    Ok(key)
}

/// Mirrors several items in one transaction (all or nothing); returns `(ref, ticket key)` in the order given.
pub fn mirror_many(
    conn: &Connection,
    refs: &[String],
    project: &str,
    repo: Option<&str>,
) -> Result<Vec<(String, String)>> {
    let tx = conn.unchecked_transaction()?;
    let out = refs.iter().map(|r| Ok((r.clone(), mirror_in(&tx, r, project, repo)?))).collect::<Result<Vec<_>>>()?;
    tx.commit()?;
    Ok(out)
}

/// `mirror` inside the caller's transaction.
fn mirror_in(tx: &Connection, r: &str, project: &str, repo: Option<&str>) -> Result<String> {
    let (src, ext) = split_ref(r)?;
    if src == "adhd" {
        bail!("{r} is already a ticket");
    }
    let it = item(tx, r)?;
    if let Some(t) = linked(tx, &it)? {
        return Ok(t.key);
    }
    if !projects::exists(tx, project)? {
        return Err(NotFound(format!("no project {project}")).into());
    }
    let repo = match repo {
        Some(r) => r.to_string(),
        None => {
            projects::main_repo(tx, project)?.ok_or_else(|| anyhow!("project {project} has no repo: pass \"repo\""))?
        }
    };
    let body = format!(
        "Mirrors the {src} item \"{}\".{}{}",
        it.title,
        it.due.as_ref().map(|d| format!("\nDue: {d}")).unwrap_or_default(),
        it.url.as_ref().map(|u| format!("\nSource: {u}")).unwrap_or_default()
    );
    let key = tickets::create(
        tx,
        tickets::NewTicket { repo, title: it.title.clone(), body, project: Some(project.into()), ..Default::default() },
    )?;
    tickets::add_link(tx, &key, src, ext, &it.title, it.url.as_deref().unwrap_or(""), "mirrors this item")?;
    tx.execute("UPDATE items SET ticket=? WHERE source=? AND ext_id=?", params![key, src, ext])?;
    push(tx, &crate::util::now_iso(), src, ext, "mirror", json!({"ticket": key}))?;
    Ok(key)
}

/// Sets or clears (`None`) the due date of items and ADHDev tickets, `(ref, date)` each, all or nothing. What it
/// changes depends on the due-date mode of the item's project (see `projects::due_mode`):
/// `write_back` sets `items.due` and queues a `due` outbox row (a pending one of the item is replaced), `override`
/// sets `due_local`, `local_only` sets `due_local` of a mirrored item and refuses an unmirrored one. A ticket
/// always takes `tickets.due`. Returns how many refs it set.
pub fn set_due(conn: &Connection, now_ms: i64, dues: &[(String, Option<String>)]) -> Result<usize> {
    let tx = conn.unchecked_transaction()?;
    let at = iso_from_ms(now_ms);
    for (r, date) in dues {
        let (src, key) = split_ref(r)?;
        if date.as_deref().is_some_and(|d| d.len() != 10 || d.parse::<NaiveDate>().is_err()) {
            bail!("due of {r} must be YYYY-MM-DD or null");
        }
        if src == "adhd" {
            if tx.execute("UPDATE tickets SET due=? WHERE key=?", params![date, key])? == 0 {
                return Err(NotFound(format!("no ticket {key}")).into());
            }
            continue;
        }
        let it = item(&tx, r)?;
        let mode = projects::due_mode(
            &tx,
            it.account.as_deref().unwrap_or_default(),
            it.project.as_deref().unwrap_or_default(),
        )?;
        let local = |tx: &Connection| -> Result<()> {
            let v = Some(date.clone().unwrap_or_default());
            tx.execute("UPDATE items SET due_local=? WHERE source=? AND ext_id=?", params![v, src, key])?;
            Ok(())
        };
        match mode.as_str() {
            "override" => local(&tx)?,
            "local_only" if it.ticket.is_some() => local(&tx)?,
            "local_only" => {
                bail!(Conflict(format!("{r} is not mirrored: its due date is read-only in local_only mode")))
            }
            _ => {
                tx.execute(
                    "UPDATE items SET due=?, due_local=NULL, updated=? WHERE source=? AND ext_id=?",
                    params![date, at, src, key],
                )?;
                tx.execute(
                    "DELETE FROM outbox WHERE source=? AND ext_id=? AND op='due' AND acked IS NULL",
                    [src, key],
                )?;
                push(&tx, &at, src, key, "due", json!({"due": date, "previous": it.due}))?;
            }
        }
    }
    tx.commit()?;
    Ok(dues.len())
}

/// Finishes an item or an ADHDev ticket (`adhd:KEY`) and returns the XP it earned (0 when already done).
/// A mirrored item closes its ticket, which pays the XP.
pub fn done(conn: &Connection, now_ms: i64, r: &str) -> Result<i64> {
    let (src, key) = split_ref(r)?;
    let tx = conn.unchecked_transaction()?;
    let before = xp::total(&tx)?;
    if src == "adhd" {
        if tickets::get(&tx, key)?.status != "done" {
            tickets::close(&tx, key, None, "closed from dash")?;
        }
    } else {
        let it = item(&tx, r)?;
        if it.status != "done" {
            let at = iso_from_ms(now_ms);
            tx.execute(
                "UPDATE items SET status='done', done_at=COALESCE(done_at,?1), updated=?1 WHERE source=? AND ext_id=?",
                params![at, src, key],
            )?;
            push(&tx, &at, src, key, "done", json!({"previous": it.status}))?;
            match linked(&tx, &it)? {
                Some(t) if t.status != "done" => tickets::close(&tx, &t.key, None, "closed from dash")?,
                Some(_) => {}
                None => {
                    xp::award_item(&tx, &at, r, &it.title)?;
                }
            }
        }
    }
    let earned = xp::total(&tx)? - before;
    tx.commit()?;
    Ok(earned)
}

/// Reverses `done` and returns the XP taken back. A mirrored item reopens its ticket too.
// ponytail: a former `waiting` comes back as `todo` until the next ingest
pub fn undo(conn: &Connection, r: &str) -> Result<i64> {
    let (src, key) = split_ref(r)?;
    let tx = conn.unchecked_transaction()?;
    let before = xp::total(&tx)?;
    if src == "adhd" {
        tickets::reopen(&tx, key)?;
    } else {
        let it = item(&tx, r)?;
        tx.execute("UPDATE items SET status='todo', done_at=NULL WHERE source=? AND ext_id=?", [src, key])?;
        if it.status == "done" {
            push_undo(&tx, &crate::util::now_iso(), src, key)?;
        }
        xp::revoke(&tx, r)?;
        if let Some(t) = linked(&tx, &it)? {
            tickets::reopen(&tx, &t.key)?;
        }
    }
    let taken = before - xp::total(&tx)?;
    tx.commit()?;
    Ok(taken)
}

/// Takes an item out of `waiting` (an ADHDev ticket, `adhd:KEY`, goes to `todo`). An external item queues a `status`
/// outbox row; until it is acked ingest keeps `todo`.
pub fn unblock(conn: &Connection, r: &str) -> Result<()> {
    let (src, key) = split_ref(r)?;
    let tx = conn.unchecked_transaction()?;
    if src == "adhd" {
        let t = tickets::get(&tx, key)?;
        if matches!(t.status.as_str(), "done" | "canceled") {
            bail!(Conflict(format!("{r} is {}", t.status)));
        }
        let f = json!({"status": "todo"});
        tickets::update(&tx, key, f.as_object().unwrap_or(&Default::default()), None)?;
    } else {
        let it = item(&tx, r)?;
        if it.status != "waiting" {
            bail!(Conflict(format!("{r} is not waiting")));
        }
        tx.execute(
            "UPDATE items SET status='todo', updated=? WHERE source=? AND ext_id=?",
            params![crate::util::now_iso(), src, key],
        )?;
        push(&tx, &crate::util::now_iso(), src, key, "status", json!({"status": "todo", "previous": "waiting"}))?;
    }
    tx.commit()?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::temp_db;
    use serde_json::json;

    const T0: i64 = 1_796_000_000_000;

    fn one(c: &Connection, now: i64, v: Value) -> Result<usize> {
        ingest(c, now, "secretary", &[v])
    }

    fn status(c: &Connection, ext: &str) -> (String, Option<String>) {
        c.query_row("SELECT status, done_at FROM items WHERE ext_id=?", [ext], |r| Ok((r.get(0)?, r.get(1)?))).unwrap()
    }

    fn project(c: &Connection) {
        tickets::ensure_project(c, "P").unwrap();
        projects::set_repo(c, "P", "repo").unwrap();
    }

    #[test]
    fn ingest_upserts_and_keeps_the_first_done_at() {
        let (_d, c) = temp_db();
        one(
            &c,
            T0,
            json!({"ext_id":"n1","title":"a","status":"waiting","account":"PSA","project":"X","due":"2026-12-05"}),
        )
        .unwrap();
        assert_eq!(status(&c, "n1").0, "waiting");
        one(&c, T0 + 1000, json!({"ext_id":"n1","title":"a2","status":"done","done_at":"2026-12-01T09:00:00.000Z"}))
            .unwrap();
        one(&c, T0 + 2000, json!({"ext_id":"n1","title":"a3","status":"done","done_at":"2026-12-02T09:00:00.000Z"}))
            .unwrap();
        assert_eq!(status(&c, "n1"), ("done".into(), Some("2026-12-01T09:00:00.000Z".into())));
        let (title, account): (String, Option<String>) =
            c.query_row("SELECT title, account FROM items", [], |r| Ok((r.get(0)?, r.get(1)?))).unwrap();
        assert_eq!((title.as_str(), account), ("a3", None), "full-state upsert clears absent fields");
        let n: i64 = c.query_row("SELECT count(*) FROM items", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 1);
        let a: i64 = c.query_row("SELECT count(*) FROM accounts WHERE name='PSA'", [], |r| r.get(0)).unwrap();
        assert_eq!(a, 1, "accounts are created on ingest");
        assert_eq!(xp::total(&c).unwrap(), 10, "paid once, at the first done_at");
    }

    #[test]
    fn an_item_first_seen_as_done_earns_nothing() {
        let (_d, c) = temp_db();
        one(&c, T0, json!({"ext_id":"old","title":"t","status":"done","done_at":"2026-11-01T09:00:00.000Z"})).unwrap();
        one(&c, T0, json!({"ext_id":"old","title":"t","status":"done"})).unwrap();
        assert_eq!(xp::total(&c).unwrap(), 0);
        assert_eq!(status(&c, "old").0, "done");
    }

    #[test]
    fn secretary_statuses_pass_through_and_bad_input_rejects_the_whole_batch() {
        let (_d, c) = temp_db();
        for s in ["todo", "doing", "waiting", "done"] {
            one(&c, T0, json!({"ext_id": s, "title": s, "status": s})).unwrap();
            assert_eq!(status(&c, s).0, s);
        }
        let batch = [json!({"ext_id":"ok","title":"fine"}), json!({"ext_id":"bad","title":"x","status":"nope"})];
        let e = ingest(&c, T0, "secretary", &batch).unwrap_err();
        assert!(format!("{e:#}").contains("item 1") && format!("{e:#}").contains("status must be"), "{e:#}");
        let n: i64 = c.query_row("SELECT count(*) FROM items WHERE ext_id IN ('ok','bad')", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 0, "transactional");
        for bad in [
            json!({"title":"no id"}),
            json!({"ext_id":"x"}),
            json!({"ext_id":"x","title":"t","due":"soon"}),
            json!({"ext_id":"x","title":"t","status":"done","done_at":"yesterday"}),
            json!({"ext_id":5,"title":"t"}),
            json!("str"),
        ] {
            assert!(one(&c, T0, bad.clone()).is_err(), "{bad}");
        }
        assert!(ingest(&c, T0, "", &[]).is_err() && ingest(&c, T0, "adhd", &[]).is_err());
        assert_eq!(ingest(&c, T0, "secretary", &[]).unwrap(), 0);
    }

    #[test]
    fn mirror_is_idempotent_links_both_ways_and_rolls_back_on_failure() {
        let (_d, c) = temp_db();
        one(&c, T0, json!({"ext_id":"n1","title":"write mail","due":"2026-12-05","url":"https://n/1"})).unwrap();
        let e = mirror(&c, "secretary:n1", "Nope", None).unwrap_err();
        assert!(e.downcast_ref::<NotFound>().is_some());
        tickets::ensure_project(&c, "NoRepo").unwrap();
        assert!(mirror(&c, "secretary:n1", "NoRepo", None).is_err());
        let tickets_n =
            |c: &Connection| -> i64 { c.query_row("SELECT count(*) FROM tickets", [], |r| r.get(0)).unwrap() };
        assert_eq!(tickets_n(&c), 0, "failures leave nothing behind");
        project(&c);
        let k = mirror(&c, "secretary:n1", "P", None).unwrap();
        assert_eq!(mirror(&c, "secretary:n1", "P", None).unwrap(), k);
        assert_eq!(tickets_n(&c), 1);
        let t = tickets::get(&c, &k).unwrap();
        assert!(t.body.contains("Due: 2026-12-05") && t.body.contains("https://n/1"), "{}", t.body);
        assert_eq!(tickets::links(&c, &k).unwrap()[0]["ref"], "n1");
        let linked: String = c.query_row("SELECT ticket FROM items", [], |r| r.get(0)).unwrap();
        assert_eq!(linked, k);
        assert!(mirror(&c, "adhd:X-1", "P", None).is_err());
        assert!(mirror(&c, "secretary:missing", "P", None).unwrap_err().downcast_ref::<NotFound>().is_some());
    }

    #[test]
    fn done_and_undo_an_external_item() {
        let (_d, c) = temp_db();
        one(&c, T0, json!({"ext_id":"n1","title":"t"})).unwrap();
        assert_eq!(done(&c, T0, "secretary:n1").unwrap(), 10);
        assert_eq!(done(&c, T0, "secretary:n1").unwrap(), 0, "already done");
        assert_eq!(status(&c, "n1").0, "done");
        assert_eq!(undo(&c, "secretary:n1").unwrap(), 10);
        assert_eq!(status(&c, "n1"), ("todo".into(), None));
        assert_eq!(xp::total(&c).unwrap(), 0);
        assert!(done(&c, T0, "secretary:nope").unwrap_err().downcast_ref::<NotFound>().is_some());
        assert!(done(&c, T0, "nocolon").is_err());
    }

    #[test]
    fn done_and_undo_a_ticket() {
        let (_d, c) = temp_db();
        let k = tickets::create(&c, tickets::NewTicket { repo: "r".into(), title: "t".into(), ..Default::default() })
            .unwrap();
        let r = format!("adhd:{k}");
        assert_eq!(done(&c, T0, &r).unwrap(), 10);
        assert_eq!(tickets::get(&c, &k).unwrap().status, "done");
        assert_eq!(done(&c, T0, &r).unwrap(), 0);
        assert_eq!(undo(&c, &r).unwrap(), 10);
        assert_eq!(tickets::get(&c, &k).unwrap().status, "todo");
        assert_eq!(undo(&c, &r).unwrap(), 0, "undo of an open ticket does nothing");
        assert!(done(&c, T0, "adhd:NOPE-1").unwrap_err().downcast_ref::<NotFound>().is_some());
    }

    #[test]
    fn a_mirrored_item_closes_and_reopens_its_ticket_and_pays_once() {
        let (_d, c) = temp_db();
        project(&c);
        one(&c, T0, json!({"ext_id":"n1","title":"t"})).unwrap();
        let k = mirror(&c, "secretary:n1", "P", None).unwrap();
        assert_eq!(done(&c, T0, "secretary:n1").unwrap(), 10, "ticket and item pay 10 together, not 20");
        assert_eq!(tickets::get(&c, &k).unwrap().status, "done");
        assert_eq!(status(&c, "n1").0, "done");
        assert_eq!(undo(&c, "secretary:n1").unwrap(), 10);
        assert_eq!(tickets::get(&c, &k).unwrap().status, "todo");
        assert_eq!(status(&c, "n1"), ("todo".into(), None));
        // finishing the ticket by itself (TUI, CLI) also pays once and a later ingest of "done" adds nothing
        tickets::close(&c, &k, None, "").unwrap();
        one(&c, T0, json!({"ext_id":"n1","title":"t","status":"done"})).unwrap();
        assert_eq!(xp::total(&c).unwrap(), 10);
    }

    fn ops(c: &Connection) -> Vec<(String, String, Value)> {
        pending(c, None)
            .unwrap()
            .into_iter()
            .map(|r| (r["ext_id"].as_str().unwrap().into(), r["op"].as_str().unwrap().into(), r["payload"].clone()))
            .collect()
    }

    #[test]
    fn done_undo_and_mirror_write_outbox_rows_and_collapse() {
        let (_d, c) = temp_db();
        project(&c);
        one(&c, T0, json!({"ext_id":"n1","title":"t","status":"waiting"})).unwrap();
        done(&c, T0, "secretary:n1").unwrap();
        assert_eq!(ops(&c), vec![("n1".into(), "done".into(), json!({"previous":"waiting"}))]);
        done(&c, T0, "secretary:n1").unwrap();
        assert_eq!(ops(&c).len(), 1, "no row for a no-op");
        undo(&c, "secretary:n1").unwrap();
        assert!(ops(&c).is_empty(), "done then undo before the ack cancel out");
        done(&c, T0, "secretary:n1").unwrap();
        let ids: Vec<i64> = pending(&c, None).unwrap().iter().map(|r| r["id"].as_i64().unwrap()).collect();
        assert_eq!(ack(&c, T0, &ids).unwrap(), 1);
        assert_eq!(ack(&c, T0, &ids).unwrap(), 0, "idempotent");
        assert_eq!(ack(&c, T0, &[424242]).unwrap(), 0, "unknown ids are ignored");
        assert!(ops(&c).is_empty());
        undo(&c, "secretary:n1").unwrap();
        assert_eq!(
            ops(&c),
            vec![("n1".into(), "undo".into(), json!({"status":"todo"}))],
            "local undo restored todo before the second done"
        );
        let k = mirror(&c, "secretary:n1", "P", None).unwrap();
        mirror(&c, "secretary:n1", "P", None).unwrap();
        let o = ops(&c);
        assert_eq!(o.len(), 2, "mirror once, in order after the undo");
        assert_eq!((o[1].1.as_str(), &o[1].2), ("mirror", &json!({"ticket": k})));
        assert!(pending(&c, Some("other")).unwrap().is_empty());
        // undo carries the status before the done: waiting
        one(&c, T0, json!({"ext_id":"n3","title":"t","status":"waiting"})).unwrap();
        done(&c, T0, "secretary:n3").unwrap();
        let ids: Vec<i64> = pending(&c, None)
            .unwrap()
            .iter()
            .filter(|r| r["ext_id"] == "n3")
            .map(|r| r["id"].as_i64().unwrap())
            .collect();
        ack(&c, T0, &ids).unwrap();
        undo(&c, "secretary:n3").unwrap();
        assert_eq!(ops(&c).last().unwrap().2, json!({"status":"waiting"}));
        // a ticket or an undone item that was never done writes nothing
        undo(&c, "secretary:n1").unwrap();
        assert_eq!(ops(&c).len(), 3, "undo of an open item writes nothing");
    }

    #[test]
    fn finishing_a_mirrored_ticket_writes_the_item_outbox_row() {
        let (_d, c) = temp_db();
        project(&c);
        one(&c, T0, json!({"ext_id":"n1","title":"t"})).unwrap();
        let k = mirror(&c, "secretary:n1", "P", None).unwrap();
        let first = pending(&c, None).unwrap();
        ack(&c, T0, &[first[0]["id"].as_i64().unwrap()]).unwrap();
        tickets::close(&c, &k, None, "").unwrap();
        assert_eq!(ops(&c), vec![("n1".into(), "done".into(), json!({"previous":"todo"}))]);
        tickets::reopen(&c, &k).unwrap();
        assert!(ops(&c).is_empty(), "close then reopen cancel out");
        tickets::close(&c, &k, None, "").unwrap();
        let ids: Vec<i64> = pending(&c, None).unwrap().iter().map(|r| r["id"].as_i64().unwrap()).collect();
        ack(&c, T0, &ids).unwrap();
        tickets::reopen(&c, &k).unwrap();
        assert_eq!(ops(&c)[0].1, "undo");
        // a plain ticket has no item: nothing is written
        let t = tickets::create(&c, tickets::NewTicket { repo: "r".into(), title: "x".into(), ..Default::default() })
            .unwrap();
        let before = ops(&c).len();
        tickets::close(&c, &t, None, "").unwrap();
        assert_eq!(ops(&c).len(), before);
        // item.done through the item path writes exactly one row
        let (_d2, c2) = temp_db();
        project(&c2);
        one(&c2, T0, json!({"ext_id":"n2","title":"t"})).unwrap();
        mirror(&c2, "secretary:n2", "P", None).unwrap();
        done(&c2, T0, "secretary:n2").unwrap();
        assert_eq!(ops(&c2).iter().filter(|o| o.1 == "done").count(), 1);
    }

    #[test]
    fn ingest_keeps_the_status_while_a_row_is_pending() {
        let (_d, c) = temp_db();
        one(&c, T0, json!({"ext_id":"n1","title":"old","status":"todo"})).unwrap();
        done(&c, T0, "secretary:n1").unwrap();
        one(&c, T0 + 1000, json!({"ext_id":"n1","title":"new","status":"todo","due":"2026-12-09"})).unwrap();
        let (title, due): (String, Option<String>) =
            c.query_row("SELECT title, due FROM items", [], |r| Ok((r.get(0)?, r.get(1)?))).unwrap();
        assert_eq!((status(&c, "n1").0.as_str(), title.as_str(), due.as_deref()), ("done", "new", Some("2026-12-09")));
        assert_eq!(xp::total(&c).unwrap(), 10);
        let ids: Vec<i64> = pending(&c, None).unwrap().iter().map(|r| r["id"].as_i64().unwrap()).collect();
        ack(&c, T0, &ids).unwrap();
        one(&c, T0 + 2000, json!({"ext_id":"n1","title":"new","status":"waiting"})).unwrap();
        assert_eq!(status(&c, "n1").0, "waiting", "overwritten after the ack");
        // a pending row of another item does not protect this one
        one(&c, T0, json!({"ext_id":"n2","title":"t"})).unwrap();
        done(&c, T0, "secretary:n2").unwrap();
        one(&c, T0, json!({"ext_id":"n1","title":"new","status":"todo"})).unwrap();
        assert_eq!(status(&c, "n1").0, "todo");
    }

    #[test]
    fn only_done_and_undo_collapse_and_guard_the_status() {
        let (_d, c) = temp_db();
        one(&c, T0, json!({"ext_id":"n1","title":"t"})).unwrap();
        done(&c, T0, "secretary:n1").unwrap();
        // a `due` or `mirror` row next to a pending `done` leaves it alone, and is not collapsed by it
        push(&c, "x", "secretary", "n1", "due", json!({"due": "2026-12-09", "previous": null})).unwrap();
        push(&c, "x", "secretary", "n1", "mirror", json!({"ticket": "K-1"})).unwrap();
        let o: Vec<String> = ops(&c).into_iter().map(|o| o.1).collect();
        assert_eq!(o, ["done", "due", "mirror"]);
        // ... and an undo still cancels the done, whatever lies between them
        undo(&c, "secretary:n1").unwrap();
        let o: Vec<String> = ops(&c).into_iter().map(|o| o.1).collect();
        assert_eq!(o, ["due", "mirror"]);
        // pending due/mirror rows alone do not freeze the status
        one(&c, T0 + 1000, json!({"ext_id":"n1","title":"t","status":"waiting"})).unwrap();
        assert_eq!(status(&c, "n1").0, "waiting");
    }

    fn set_mode(c: &Connection, mode: &str) {
        projects::ensure_account(c, "PSA").unwrap();
        let f = json!({"due_edits": mode});
        projects::update_account(c, "PSA", f.as_object().unwrap()).unwrap();
    }

    fn due_cols(c: &Connection, ext: &str) -> (Option<String>, Option<String>) {
        c.query_row("SELECT due, due_local FROM items WHERE ext_id=?", [ext], |r| Ok((r.get(0)?, r.get(1)?))).unwrap()
    }

    fn tdue(c: &Connection, key: &str) -> Option<String> {
        c.query_row("SELECT due FROM tickets WHERE key=?", [key], |r| r.get(0)).unwrap()
    }

    fn d(r: &str, v: Option<&str>) -> (String, Option<String>) {
        (r.into(), v.map(Into::into))
    }

    const ITEM: &str = r#"{"ext_id":"n1","title":"t","account":"PSA","project":"X","due":"2026-12-05"}"#;

    #[test]
    fn write_back_sets_the_due_queues_a_row_and_the_last_one_wins() {
        let (_d, c) = temp_db();
        one(&c, T0, serde_json::from_str(ITEM).unwrap()).unwrap();
        set_due(&c, T0, &[d("secretary:n1", Some("2026-12-09"))]).unwrap();
        assert_eq!(due_cols(&c, "n1"), (Some("2026-12-09".into()), None));
        set_due(&c, T0, &[d("secretary:n1", None)]).unwrap();
        assert_eq!(due_cols(&c, "n1").0, None);
        assert_eq!(
            ops(&c),
            vec![("n1".into(), "due".into(), json!({"due": null, "previous": "2026-12-09"}))],
            "one pending due row, the last write"
        );
        assert!(set_due(&c, T0, &[d("secretary:n1", Some("2026-12-1"))]).is_err());
        assert!(set_due(&c, T0, &[d("secretary:nope", None)]).unwrap_err().downcast_ref::<NotFound>().is_some());
    }

    #[test]
    fn a_pending_due_survives_a_done_and_a_pending_done_survives_a_due() {
        let (_d, c) = temp_db();
        one(&c, T0, serde_json::from_str(ITEM).unwrap()).unwrap();
        done(&c, T0, "secretary:n1").unwrap();
        set_due(&c, T0, &[d("secretary:n1", Some("2026-12-09"))]).unwrap();
        let o: Vec<String> = ops(&c).into_iter().map(|o| o.1).collect();
        assert_eq!(o, ["done", "due"]);
        undo(&c, "secretary:n1").unwrap();
        let o: Vec<String> = ops(&c).into_iter().map(|o| o.1).collect();
        assert_eq!(o, ["due"], "undo cancels the done, not the due");
    }

    #[test]
    fn ingest_keeps_the_due_while_a_due_row_is_pending_and_never_touches_due_local() {
        let (_d, c) = temp_db();
        one(&c, T0, serde_json::from_str(ITEM).unwrap()).unwrap();
        set_due(&c, T0, &[d("secretary:n1", Some("2026-12-09"))]).unwrap();
        one(&c, T0 + 1000, json!({"ext_id":"n1","title":"new","account":"PSA","project":"X","due":"2026-12-05"}))
            .unwrap();
        assert_eq!(due_cols(&c, "n1").0.as_deref(), Some("2026-12-09"), "the stored due wins while pending");
        let t: String = c.query_row("SELECT title FROM items", [], |r| r.get(0)).unwrap();
        assert_eq!(t, "new", "other fields still update");
        let ids: Vec<i64> = pending(&c, None).unwrap().iter().map(|r| r["id"].as_i64().unwrap()).collect();
        ack(&c, T0, &ids).unwrap();
        one(&c, T0 + 2000, json!({"ext_id":"n1","title":"new","account":"PSA","project":"X","due":"2026-12-05"}))
            .unwrap();
        assert_eq!(due_cols(&c, "n1").0.as_deref(), Some("2026-12-05"), "after the ack Notion's date wins");
        // the override is stored apart and every ingest, with or without a due, leaves it alone
        c.execute("UPDATE items SET due_local='2026-12-20'", []).unwrap();
        one(&c, T0 + 3000, json!({"ext_id":"n1","title":"new","account":"PSA","project":"X"})).unwrap();
        assert_eq!(due_cols(&c, "n1"), (None, Some("2026-12-20".into())));
    }

    #[test]
    fn override_and_local_only_keep_the_date_local() {
        let (_d, c) = temp_db();
        project(&c);
        set_mode(&c, "override");
        one(&c, T0, serde_json::from_str(ITEM).unwrap()).unwrap();
        set_due(&c, T0, &[d("secretary:n1", Some("2026-12-09"))]).unwrap();
        assert_eq!(due_cols(&c, "n1"), (Some("2026-12-05".into()), Some("2026-12-09".into())));
        set_due(&c, T0, &[d("secretary:n1", None)]).unwrap();
        assert_eq!(due_cols(&c, "n1").1.as_deref(), Some(""), "cleared locally");
        assert!(ops(&c).is_empty(), "nothing is written back");
        // local_only: an unmirrored item is refused and the whole batch rolls back
        set_mode(&c, "local_only");
        one(&c, T0, json!({"ext_id":"n2","title":"t2","account":"PSA","project":"X"})).unwrap();
        let k = tickets::create(
            &c,
            tickets::NewTicket {
                repo: "r".into(),
                title: "mine".into(),
                project: Some("P".into()),
                ..Default::default()
            },
        )
        .unwrap();
        let both = [
            d(&format!("adhd:{k}"), Some("2026-12-11")),
            d("secretary:n1", Some("2026-12-30")),
            d("secretary:n2", Some("2026-12-31")),
        ];
        let e = set_due(&c, T0, &both).unwrap_err();
        assert!(e.downcast_ref::<Conflict>().is_some(), "{e:#}");
        assert_eq!(due_cols(&c, "n1").1.as_deref(), Some(""), "rolled back");
        assert_eq!(tdue(&c, &k), None, "rolled back");
        // a mirrored item counts as local
        mirror(&c, "secretary:n2", "P", None).unwrap();
        set_due(&c, T0, &[both[0].clone(), both[2].clone()]).unwrap();
        assert_eq!(due_cols(&c, "n2"), (None, Some("2026-12-31".into())));
        assert_eq!(tdue(&c, &k).as_deref(), Some("2026-12-11"));
        assert!(ops(&c).iter().all(|o| o.1 == "mirror"));
    }

    #[test]
    fn mirror_many_is_one_idempotent_transaction() {
        let (_d, c) = temp_db();
        project(&c);
        for id in ["a", "b"] {
            one(&c, T0, json!({"ext_id": id, "title": id})).unwrap();
        }
        let refs: Vec<String> = ["secretary:a", "secretary:b"].map(String::from).into();
        let first = mirror_many(&c, &refs, "P", None).unwrap();
        assert_eq!(first.iter().map(|m| m.0.as_str()).collect::<Vec<_>>(), ["secretary:a", "secretary:b"]);
        assert_ne!(first[0].1, first[1].1);
        assert_eq!(mirror_many(&c, &refs, "P", None).unwrap(), first, "idempotent");
        assert_eq!(ops(&c).len(), 2);
        // one bad ref rolls the others back
        one(&c, T0, json!({"ext_id": "c", "title": "c"})).unwrap();
        let bad: Vec<String> = ["secretary:c", "secretary:nope"].map(String::from).into();
        assert!(mirror_many(&c, &bad, "P", None).unwrap_err().downcast_ref::<NotFound>().is_some());
        let linked: i64 = c.query_row("SELECT count(*) FROM items WHERE ticket IS NOT NULL", [], |r| r.get(0)).unwrap();
        let n: i64 = c.query_row("SELECT count(*) FROM tickets", [], |r| r.get(0)).unwrap();
        assert_eq!((linked, n, ops(&c).len()), (2, 2, 2));
        assert!(mirror_many(&c, &refs, "Nope", None).is_ok(), "already mirrored: nothing to look up");
        assert!(mirror_many(&c, &bad[..1], "Nope", None).is_err());
    }

    #[test]
    fn unblock_queues_a_status_row_that_ingest_respects_until_acked() {
        let (_d, c) = temp_db();
        one(&c, T0, json!({"ext_id":"n1","title":"t","status":"waiting"})).unwrap();
        one(&c, T0, json!({"ext_id":"n2","title":"t","status":"todo"})).unwrap();
        assert!(unblock(&c, "secretary:n2").unwrap_err().downcast_ref::<Conflict>().is_some(), "not waiting");
        unblock(&c, "secretary:n1").unwrap();
        assert_eq!(status(&c, "n1").0, "todo");
        let o = ops(&c);
        assert_eq!(o, [("n1".to_string(), "status".to_string(), json!({"status": "todo", "previous": "waiting"}))]);
        one(&c, T0 + 1000, json!({"ext_id":"n1","title":"t","status":"waiting"})).unwrap();
        assert_eq!(status(&c, "n1").0, "todo", "the source has not seen it yet");
        let ids: Vec<i64> = pending(&c, None).unwrap().iter().map(|r| r["id"].as_i64().unwrap()).collect();
        ack(&c, T0, &ids).unwrap();
        one(&c, T0 + 2000, json!({"ext_id":"n1","title":"t","status":"waiting"})).unwrap();
        assert_eq!(status(&c, "n1").0, "waiting", "after the ack the source wins");
    }

    #[test]
    fn unblock_sends_an_adhd_ticket_to_todo() {
        let (_d, c) = temp_db();
        let k = tickets::create(
            &c,
            tickets::NewTicket {
                repo: "r".into(),
                title: "t".into(),
                status: Some("backlog".into()),
                ..Default::default()
            },
        )
        .unwrap();
        unblock(&c, &format!("adhd:{k}")).unwrap();
        assert_eq!(tickets::get(&c, &k).unwrap().status, "todo");
        assert!(pending(&c, None).unwrap().is_empty());
        tickets::close(&c, &k, None, "x").unwrap();
        assert!(unblock(&c, &format!("adhd:{k}")).is_err());
    }
}
