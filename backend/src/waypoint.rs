//! A ticket's Waypoint case, which Review shows: the case linked to the ticket, else one Waypoint makes for it from
//! the ticket and its Claude transcripts (`POST /api/cases/for-ticket`), linked on the way.
use crate::connections::Endpoints;
use crate::tickets;
use crate::util::http_post;
use anyhow::{anyhow, Result};
use rusqlite::Connection;
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::time::Duration;

/// Importing a long transcript takes Waypoint a while.
const CREATE_TIMEOUT: Duration = Duration::from_secs(30);

pub fn case(conn: &Connection, key: &str) -> Result<Value> {
    case_with(conn, key, &Endpoints::default(), &crate::paths::home().join(".claude/projects"))
}

/// `{case_id, url}`, or `{error}` when Waypoint does not answer: Review shows that instead of failing.
pub fn case_with(conn: &Connection, key: &str, ep: &Endpoints, projects: &Path) -> Result<Value> {
    let t = tickets::get(conn, key)?;
    let found = |id: &str| json!({"case_id": id, "url": format!("http://{}/#/c/{id}/case?host=adhdev", ep.waypoint)});
    let linked = tickets::links(conn, key)?.into_iter().find(|l| l["kind"] == "waypoint");
    if let Some(id) = linked.as_ref().and_then(|l| l["ref"].as_str()) {
        return Ok(found(id));
    }
    let body = json!({
        "key": key,
        "title": t.title,
        "body": t.body,
        "repo": tickets::repo_path(conn, &t.repo)?.unwrap_or_default(),
        "transcripts": transcripts(conn, key, t.session.as_deref(), projects)?,
    });
    let Some(answer) = http_post(&ep.waypoint, "/api/cases/for-ticket", &body.to_string(), CREATE_TIMEOUT) else {
        return Ok(json!({"error": format!("Waypoint did not answer on {}", ep.waypoint)}));
    };
    let id = serde_json::from_str::<Value>(&answer)?["caseId"]
        .as_str()
        .ok_or_else(|| anyhow!("Waypoint answered without a caseId"))?
        .to_string();
    tickets::link_case(conn, key, &id, &t.title, None)?;
    Ok(found(&id))
}

/// The transcripts of the ticket's Claude sessions (its ACP sessions and the session it was started in), wherever
/// under `projects` Claude Code filed them.
fn transcripts(conn: &Connection, key: &str, session: Option<&str>, projects: &Path) -> Result<Vec<PathBuf>> {
    let mut ids: Vec<String> = conn
        .prepare("SELECT session_id FROM acp_sessions WHERE key=? AND session_id IS NOT NULL ORDER BY started")?
        .query_map([key], |r| r.get(0))?
        .collect::<std::result::Result<_, _>>()?;
    ids.extend(session.map(String::from));
    let dirs: Vec<PathBuf> =
        std::fs::read_dir(projects).map(|d| d.flatten().map(|e| e.path()).collect()).unwrap_or_default();
    let mut out = vec![];
    for id in ids {
        let hit = dirs.iter().map(|d| d.join(format!("{id}.jsonl"))).find(|p| p.is_file());
        if let Some(p) = hit.filter(|p| !out.contains(p)) {
            out.push(p);
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::{temp_db, tempdir::Dir};
    use crate::tickets::tests::new;
    use std::io::{Read, Write};

    /// A one-shot Waypoint that answers `for-ticket` with `answer` and hands back the request it got.
    fn waypoint(answer: &'static str) -> (String, std::sync::mpsc::Receiver<String>) {
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = l.local_addr().unwrap().to_string();
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let (mut s, _) = l.accept().unwrap();
            let mut got = String::new();
            let mut buf = [0u8; 4096];
            // Headers and body may come in separate writes: read until the whole body is in.
            while let Ok(n @ 1..) = s.read(&mut buf) {
                got.push_str(&String::from_utf8_lossy(&buf[..n]));
                let Some((head, body)) = got.split_once("\r\n\r\n") else { continue };
                let len = head.lines().find_map(|l| {
                    l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().parse::<usize>().unwrap())
                });
                if body.len() >= len.unwrap_or(0) {
                    break;
                }
            }
            tx.send(got).unwrap();
            let _ = write!(s, "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{answer}", answer.len());
        });
        (addr, rx)
    }

    fn ep(waypoint: &str) -> Endpoints {
        Endpoints { waypoint: waypoint.into(), ..Endpoints::default() }
    }

    #[test]
    fn a_linked_case_is_returned_without_asking_waypoint() {
        let (_d, c) = temp_db();
        let key = tickets::create(&c, new("r", "t")).unwrap();
        tickets::link_case(&c, &key, "s-1", "t", None).unwrap();
        let v = case_with(&c, &key, &ep("127.0.0.1:1"), Path::new("/nonexistent")).unwrap();
        assert_eq!(v, json!({"case_id": "s-1", "url": "http://127.0.0.1:1/#/c/s-1/case?host=adhdev"}));
    }

    #[test]
    fn a_missing_waypoint_is_an_answer_not_a_failure() {
        let (_d, c) = temp_db();
        let key = tickets::create(&c, new("r", "t")).unwrap();
        let v = case_with(&c, &key, &ep("127.0.0.1:1"), Path::new("/nonexistent")).unwrap();
        assert!(v["error"].as_str().unwrap().contains("did not answer"), "{v}");
    }

    #[test]
    fn an_unlinked_ticket_gets_a_case_made_from_its_transcripts_and_linked() {
        let (_d, c) = temp_db();
        let key = tickets::create(&c, new("r", "Push it")).unwrap();
        c.execute(
            "INSERT INTO acp_sessions(key,session_id,cwd,kind,started) VALUES(?,'sid-1','/r','ticket','x')",
            [&key],
        )
        .unwrap();
        let projects = Dir::new();
        std::fs::create_dir_all(projects.path().join("-r")).unwrap();
        std::fs::write(projects.path().join("-r/sid-1.jsonl"), "{}").unwrap();

        let (addr, got) = waypoint(r#"{"caseId":"s-9"}"#);
        let v = case_with(&c, &key, &ep(&addr), projects.path()).unwrap();
        assert_eq!(v["case_id"], "s-9");
        let request = got.recv().unwrap();
        let body: Value = serde_json::from_str(request.split("\r\n\r\n").nth(1).unwrap()).unwrap();
        assert_eq!(body["key"], key.as_str());
        assert_eq!(body["title"], "Push it");
        assert_eq!(body["transcripts"], json!([projects.path().join("-r/sid-1.jsonl")]));
        // Linked now: the next call does not ask Waypoint again.
        assert_eq!(case_with(&c, &key, &ep("127.0.0.1:1"), projects.path()).unwrap()["case_id"], "s-9");
    }
}
