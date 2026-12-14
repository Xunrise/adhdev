//! Pieces: lines of a file the reader blurred as one. The daemon keeps them with Claude's one-line summary; the
//! editor finds a piece again by its first line's text, so `start_line` and `end_line` are only where it was.
use crate::db::rows;
use crate::tools::{int_arg, str_arg};
use crate::util::{now_iso, NotFound};
use anyhow::{bail, Result};
use rusqlite::{params, Connection};
use serde_json::{json, Value};
use std::time::Duration;

const TIMEOUT: Duration = Duration::from_secs(60);
const PROMPT: &str = "The code on stdin is one piece of a file. Say what the piece does as a whole, in at most 10 words of plain-language pseudocode. No line numbers, no code, no line-by-line account. Reply with the summary only.";
/// A summary longer than this is cut: the card shows one line.
const MAX_SUMMARY: usize = 120;

fn shape(mut p: Value) -> Value {
    p["start"] = p["start_line"].take();
    p["end"] = p["end_line"].take();
    p["first"] = p["first_line"].take();
    for k in ["repo", "path", "created"] {
        p.as_object_mut().map(|o| o.remove(k));
    }
    p
}

/// The repo and path a piece belongs to: the ticket's repo (or the No task `repo:<name>`), and the file's path inside it.
fn file(conn: &Connection, a: &Value) -> Result<(String, String)> {
    Ok((crate::workbench::repo_of(conn, &str_arg(a, "ticket")?)?, str_arg(a, "path")?))
}

pub fn add(conn: &Connection, a: &Value) -> Result<Value> {
    add_with(conn, &crate::panes::claude_bin()?, a, TIMEOUT)
}

/// `bin` and `timeout` are parameters so tests need neither the environment nor a minute.
fn add_with(conn: &Connection, bin: &str, a: &Value, timeout: Duration) -> Result<Value> {
    let (repo, path) = file(conn, a)?;
    let (start, end) = (int_arg(a, "start")?, int_arg(a, "end")?);
    let text = str_arg(a, "text")?;
    if start < 0 || end < start {
        bail!("start..end must be a range of lines, start <= end");
    }
    let first = text.lines().next().unwrap_or_default().to_string();
    let (summary, error) = match summarise(bin, &text, timeout) {
        Ok(s) => (s, None),
        Err(e) => (String::new(), Some(e.to_string())),
    };
    conn.execute(
        "INSERT INTO pieces(repo, path, first_line, start_line, end_line, summary, created) VALUES(?,?,?,?,?,?,?)",
        params![repo, path, first, start, end, summary, now_iso()],
    )?;
    let mut piece = get(conn, conn.last_insert_rowid())?;
    if let Some(e) = error {
        piece["error"] = json!(e);
    }
    Ok(piece)
}

/// One line from Claude for the lines, or an error saying why not.
fn summarise(bin: &str, text: &str, timeout: Duration) -> Result<String> {
    let out = crate::pseudo::run_claude("haiku", bin, &["--setting-sources", "project", PROMPT], text, None, timeout)?;
    let line = out.lines().map(str::trim).find(|l| !l.is_empty()).unwrap_or_default();
    let line = line.trim_matches(|c| c == '"' || c == '`');
    if line.is_empty() {
        bail!("claude replied with nothing");
    }
    Ok(line.chars().take(MAX_SUMMARY).collect())
}

fn get(conn: &Connection, id: i64) -> Result<Value> {
    let r = rows(conn, "SELECT * FROM pieces WHERE id=?", [id])?;
    r.into_iter().next().map(shape).ok_or_else(|| NotFound(format!("no piece {id}")).into())
}

pub fn list(conn: &Connection, a: &Value) -> Result<Value> {
    let (repo, path) = file(conn, a)?;
    let pieces = rows(conn, "SELECT * FROM pieces WHERE repo=? AND path=? ORDER BY start_line, id", [repo, path])?;
    Ok(json!({"pieces": pieces.into_iter().map(shape).collect::<Vec<_>>()}))
}

pub fn delete(conn: &Connection, a: &Value) -> Result<Value> {
    let id = int_arg(a, "id")?;
    if conn.execute("DELETE FROM pieces WHERE id=?", [id])? == 0 {
        return Err(NotFound(format!("no piece {id}")).into());
    }
    Ok(json!({"deleted": id}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::tempdir::Dir;
    use crate::tickets;
    use std::os::unix::fs::PermissionsExt;

    /// A stand-in claude that records its stdin in `<dir>/stdin` and prints `reply`.
    fn fake(d: &Dir, reply: &str) -> String {
        let bin = d.path().join("claude");
        let script = format!("#!/bin/sh\ncat > '{}/stdin'\n{reply}\n", d.path().display());
        std::fs::write(&bin, script).unwrap();
        std::fs::set_permissions(&bin, std::fs::Permissions::from_mode(0o755)).unwrap();
        bin.to_string_lossy().into_owned()
    }

    /// A database with a ticket on repo `demo`, and a second ticket on repo `other`.
    fn setup(d: &Dir) -> (Connection, String, String) {
        let c = crate::db::open(&d.path().join("t.db")).unwrap();
        c.execute("INSERT INTO repos(name,path) VALUES('demo','/r'),('other','/o')", []).unwrap();
        let mk = |repo: &str| {
            tickets::create(&c, tickets::NewTicket { repo: repo.into(), title: "T".into(), ..Default::default() })
                .unwrap()
        };
        let (a, b) = (mk("demo"), mk("other"));
        (c, a, b)
    }

    fn piece(ticket: &str, path: &str, start: i64, end: i64, text: &str) -> Value {
        json!({"ticket": ticket, "path": path, "start": start, "end": end, "text": text})
    }

    const T: Duration = Duration::from_secs(10);

    #[test]
    fn add_stores_the_piece_with_the_summary_and_sends_the_lines_to_claude() {
        let d = Dir::new();
        let (c, t, _) = setup(&d);
        let bin = fake(&d, "echo '  \"Totals the paid items.\"  '");
        let p = add_with(&c, &bin, &piece(&t, "src/a.rs", 4, 6, "    let a = 1;\n    let b = 2;\n"), T).unwrap();
        assert_eq!((p["start"].as_i64(), p["end"].as_i64()), (Some(4), Some(6)));
        assert_eq!(
            (p["first"].as_str(), p["summary"].as_str()),
            (Some("    let a = 1;"), Some("Totals the paid items."))
        );
        assert!(p["error"].is_null() && p["id"].as_i64().is_some());
        assert_eq!(std::fs::read_to_string(d.path().join("stdin")).unwrap(), "    let a = 1;\n    let b = 2;\n");
    }

    #[test]
    fn no_task_pieces_belong_to_the_repo_and_are_listed_with_its_tickets() {
        let d = Dir::new();
        let (c, t, _) = setup(&d);
        let bin = fake(&d, "echo 'Adds them.'");
        let p = add_with(&c, &bin, &piece("repo:demo", "a.rs", 0, 1, "x\ny"), T).unwrap();
        assert_eq!(p["summary"], "Adds them.");
        let l = list(&c, &json!({"ticket": t, "path": "a.rs"})).unwrap();
        assert_eq!(l["pieces"].as_array().unwrap().len(), 1, "the ticket on that repo sees it too");
    }

    #[test]
    fn a_failing_claude_keeps_the_piece_with_an_empty_summary() {
        let d = Dir::new();
        let (c, t, _) = setup(&d);
        let bin = fake(&d, "echo oops >&2; exit 3");
        let p = add_with(&c, &bin, &piece(&t, "a.rs", 0, 1, "x\ny"), T).unwrap();
        assert_eq!(p["summary"], "");
        assert!(p["error"].as_str().unwrap().contains("oops"));
        let l = list(&c, &json!({"ticket": t, "path": "a.rs"})).unwrap();
        assert_eq!(l["pieces"].as_array().unwrap().len(), 1, "kept for the next summary");
        let silent = fake(&d, "true");
        assert!(add_with(&c, &silent, &piece(&t, "a.rs", 3, 4, "x\ny"), T).unwrap()["error"].is_string());
    }

    #[test]
    fn a_long_summary_is_cut_to_one_line() {
        let d = Dir::new();
        let (c, t, _) = setup(&d);
        let bin = fake(&d, "echo first line; echo second line");
        assert_eq!(add_with(&c, &bin, &piece(&t, "a.rs", 0, 1, "q"), T).unwrap()["summary"], "first line");
        let bin = fake(&d, "head -c 500 /dev/zero | tr '\\0' y");
        let p = add_with(&c, &bin, &piece(&t, "a.rs", 2, 3, "q"), T).unwrap();
        assert_eq!(p["summary"].as_str().unwrap().len(), MAX_SUMMARY);
    }

    #[test]
    fn list_is_per_repo_and_path_in_order_and_delete_removes() {
        let d = Dir::new();
        let (c, t, other) = setup(&d);
        let bin = fake(&d, "echo S");
        let add = |t: &str, path: &str, s: i64| add_with(&c, &bin, &piece(t, path, s, s + 2, "q"), T).unwrap();
        let (late, early) = (add(&t, "a.rs", 30), add(&t, "a.rs", 5));
        add(&t, "b.rs", 1);
        add(&other, "a.rs", 1);
        let l = list(&c, &json!({"ticket": t, "path": "a.rs"})).unwrap();
        let starts: Vec<i64> = l["pieces"].as_array().unwrap().iter().map(|p| p["start"].as_i64().unwrap()).collect();
        assert_eq!(starts, [5, 30], "only this repo's file, by position");
        assert_eq!(delete(&c, &json!({"id": early["id"]})).unwrap()["deleted"], early["id"]);
        assert_eq!(list(&c, &json!({"ticket": t, "path": "a.rs"})).unwrap()["pieces"][0]["id"], late["id"]);
        assert!(delete(&c, &json!({"id": early["id"]})).is_err(), "already gone");
    }

    #[test]
    fn a_range_must_run_forwards_and_a_ticket_must_exist() {
        let d = Dir::new();
        let (c, t, _) = setup(&d);
        let bin = fake(&d, "echo S");
        assert!(add_with(&c, &bin, &piece(&t, "a.rs", 5, 4, "q"), T).is_err());
        assert!(add_with(&c, &bin, &piece(&t, "a.rs", -1, 4, "q"), T).is_err());
        assert!(add_with(&c, &bin, &piece("NOPE-1", "a.rs", 1, 2, "q"), T).is_err());
        assert!(add_with(&c, &bin, &json!({"ticket": t, "path": "a.rs", "start": 1, "end": 2}), T).is_err());
    }
}
