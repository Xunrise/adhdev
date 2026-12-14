//! Focus lanes: Claude's one-line notes for the cards round a function (its callers, what it uses, its tests). One
//! `claude -p` call covers every card not cached. A card's `what` is cached by its relation and code; its `task` note
//! by those and the ticket's title and body, so a changed ticket re-asks only the task notes.
use crate::panes;
use crate::tools::{opt_str, str_arg};
use crate::util::now_iso;
use anyhow::{anyhow, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::hash::{Hash, Hasher};
use std::time::{Duration, Instant};

/// Bump when the prompt or schema changes, so old cache entries stop matching.
const PROMPT_VERSION: &str = "1";
const TIMEOUT: Duration = Duration::from_secs(90);
const SCHEMA: &str = r#"{"type":"object","properties":{"cards":{"type":"array","items":{"type":"object","properties":{"id":{"type":"string"},"what":{"type":"string"},"task":{"type":"string"}},"required":["id"]}}},"required":["cards"]}"#;

fn prompt(symbol: &str) -> String {
    format!(
        "Each card is a piece of code connected to `{symbol}`: something that calls it, something it uses, or a test that reaches it. \
         A card's header says what to give for it. `what`: one plain sentence of at most 16 words saying what that code does, \
         neutral, no mention of the TASK. `task`: only when the card matters for the TASK, one sentence of at most 16 words \
         saying why; leave it out for cards that do not bear on it, most should not have one. Give only what the header asks \
         for. No code, no backticks."
    )
}

/// What one card is asked for and what is already known.
struct Card {
    id: String,
    relation: String,
    code: String,
    what: Option<String>,
    /// `Some("")` is a cached "does not matter for the task".
    task: Option<String>,
}

fn key(parts: &[&str]) -> String {
    // ponytail: DefaultHasher is not stable across Rust releases; a stale cache only costs one re-ask
    let mut h = std::collections::hash_map::DefaultHasher::new();
    (PROMPT_VERSION, parts).hash(&mut h);
    format!("{:016x}", h.finish())
}

fn get(conn: &Connection, hash: &str) -> Result<Option<String>> {
    let j: Option<String> =
        conn.query_row("SELECT json FROM lane_cache WHERE hash=?", [hash], |r| r.get(0)).optional()?;
    Ok(j.and_then(|j| serde_json::from_str::<String>(&j).ok()))
}

fn put(conn: &Connection, hash: &str, text: &str) -> Result<()> {
    conn.execute(
        "INSERT OR REPLACE INTO lane_cache(hash, prompt_version, json, created) VALUES(?,?,?,?)",
        params![hash, PROMPT_VERSION, json!(text).to_string(), now_iso()],
    )?;
    Ok(())
}

pub fn summarise(conn: &Connection, a: &Value) -> Result<Value> {
    summarise_with(conn, &panes::claude_bin()?, a, TIMEOUT)
}

/// `bin` and `timeout` are parameters so tests need neither the environment nor 90 seconds.
fn summarise_with(conn: &Connection, bin: &str, a: &Value, timeout: Duration) -> Result<Value> {
    let symbol = str_arg(a, "symbol")?;
    let raw = a["cards"].as_array().ok_or_else(|| anyhow!("cards must be an array"))?;
    // No ticket (or an unknown one): the developer is exploring, so no task notes.
    let task = opt_str(a, "ticket")
        .map(|k| crate::tickets::find(conn, &k))
        .transpose()?
        .flatten()
        .map(|t| format!("{}\n{}", t.title, t.body));
    let mut cards: Vec<Card> = Vec::new();
    for c in raw {
        let id = c["id"].as_str().ok_or_else(|| anyhow!("every card needs an id"))?.to_string();
        if cards.iter().any(|k| k.id == id) {
            continue;
        }
        let (relation, code) = (c["relation"].as_str().unwrap_or("").to_string(), c["code"].as_str().unwrap_or(""));
        cards.push(Card {
            what: get(conn, &key(&["what", &relation, code]))?,
            task: match &task {
                Some(t) => get(conn, &key(&["task", &relation, code, t]))?,
                None => Some(String::new()),
            },
            id,
            relation,
            code: code.to_string(),
        });
    }
    let start = Instant::now();
    let todo: Vec<&Card> = cards.iter().filter(|c| c.what.is_none() || c.task.is_none()).collect();
    let cached = cards.len() - todo.len();
    let mut asked: HashMap<String, (String, Option<String>)> = HashMap::new();
    if !todo.is_empty() {
        let mut input = format!(
            "TASK:\n{}\n\nSYMBOL IN FOCUS: {symbol}\n\nCARDS:\n",
            task.as_deref().unwrap_or("(no ticket: the developer is exploring the code)")
        );
        for c in &todo {
            let wants = match (c.what.is_none(), c.task.is_none()) {
                (true, true) => "give what and task",
                (true, false) => "give what only",
                _ => "give task only",
            };
            input += &format!("--- id={} ({}) [{wants}]\n{}\n", c.id, c.relation, c.code);
        }
        let out = crate::pseudo::run_claude(
            "haiku",
            bin,
            &[
                "--setting-sources",
                "project",
                "--strict-mcp-config",
                "--output-format",
                "json",
                "--json-schema",
                SCHEMA,
                &prompt(&symbol),
            ],
            &input,
            None,
            timeout,
        )?;
        let reply: Value = serde_json::from_str(&out).map_err(|e| anyhow!("claude replied with non-JSON: {e}"))?;
        let list = reply["structured_output"]["cards"]
            .as_array()
            .ok_or_else(|| anyhow!("claude returned no cards: {}", reply["result"]))?;
        for r in list {
            let Some(id) = r["id"].as_str() else { continue };
            // ids Claude invented, or cards not asked for, are dropped
            if !todo.iter().any(|c| c.id == id) {
                continue;
            }
            let text = |k: &str| r[k].as_str().map(|s| s.trim().to_string());
            asked.insert(id.to_string(), (text("what").unwrap_or_default(), text("task")));
        }
        for c in &todo {
            let Some((what, note)) = asked.get(&c.id) else { continue };
            if c.what.is_none() && !what.is_empty() {
                put(conn, &key(&["what", &c.relation, &c.code]), what)?;
            }
            if let (None, Some(t)) = (&c.task, &task) {
                put(conn, &key(&["task", &c.relation, &c.code, t]), note.as_deref().unwrap_or(""))?;
            }
        }
    }
    let out: Vec<Value> = cards
        .iter()
        .filter_map(|c| {
            let new = asked.get(&c.id);
            let what = c.what.clone().or_else(|| new.map(|n| n.0.clone())).filter(|w| !w.is_empty())?;
            let note = c.task.clone().or_else(|| new.and_then(|n| n.1.clone())).filter(|t| !t.is_empty());
            let mut v = json!({"id": c.id, "what": what});
            if let Some(t) = note {
                v["task"] = json!(t);
            }
            Some(v)
        })
        .collect();
    Ok(json!({"cards": out, "secs": start.elapsed().as_secs_f64(), "cached": cached}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::tempdir::Dir;
    use crate::tickets;
    use std::os::unix::fs::PermissionsExt;

    /// A stand-in claude that counts its calls in `<dir>/calls`, keeps its stdin in `<dir>/stdin` and prints `reply`.
    fn fake(d: &Dir, reply: &str) -> String {
        let bin = d.path().join("claude");
        let script = format!("#!/bin/sh\necho x >> '{0}/calls'\ncat > '{0}/stdin'\n{reply}\n", d.path().display());
        std::fs::write(&bin, script).unwrap();
        std::fs::set_permissions(&bin, std::fs::Permissions::from_mode(0o755)).unwrap();
        bin.to_string_lossy().into_owned()
    }

    fn calls(d: &Dir) -> usize {
        std::fs::read_to_string(d.path().join("calls")).map(|s| s.lines().count()).unwrap_or(0)
    }

    fn stdin(d: &Dir) -> String {
        std::fs::read_to_string(d.path().join("stdin")).unwrap()
    }

    fn setup(d: &Dir) -> (Connection, String) {
        let c = crate::db::open(&d.path().join("t.db")).unwrap();
        c.execute("INSERT INTO repos(name,path) VALUES('demo','/r')", []).unwrap();
        let key = tickets::create(
            &c,
            tickets::NewTicket {
                repo: "demo".into(),
                title: "Speed up recent".into(),
                body: "It is slow".into(),
                ..Default::default()
            },
        )
        .unwrap();
        (c, key)
    }

    const T: Duration = Duration::from_secs(10);
    const OK: &str = r#"echo '{"result":"","structured_output":{"cards":[{"id":"c0","what":"Lists tickets.","task":"It is the slow one."},{"id":"c1","what":"Checks a limit."},{"id":"zz","what":"invented"}]}}'"#;

    fn args(ticket: &str) -> Value {
        json!({"ticket": ticket, "symbol": "recent", "cards": [
            {"id": "c0", "relation": "callers · calls it", "code": "fn a() { recent() }"},
            {"id": "c1", "relation": "tests · calls it directly", "code": "fn t() { recent() }"}]})
    }

    #[test]
    fn one_call_covers_every_card_and_a_second_is_fully_cached() {
        let d = Dir::new();
        let (c, t) = setup(&d);
        let bin = fake(&d, OK);
        let r = summarise_with(&c, &bin, &args(&t), T).unwrap();
        assert_eq!(calls(&d), 1);
        assert_eq!(r["cached"], 0);
        let cards = r["cards"].as_array().unwrap();
        assert_eq!(cards.len(), 2, "the invented id is dropped");
        assert_eq!(
            (cards[0]["what"].as_str(), cards[0]["task"].as_str()),
            (Some("Lists tickets."), Some("It is the slow one."))
        );
        assert!(cards[1]["task"].is_null());
        assert!(
            stdin(&d).contains("--- id=c0 (callers · calls it) [give what and task]")
                && stdin(&d).contains("Speed up recent")
        );
        assert!(r["secs"].as_f64().is_some());

        let again = summarise_with(&c, &bin, &args(&t), T).unwrap();
        assert_eq!(calls(&d), 1, "the fake was not asked again");
        assert_eq!((again["cached"].as_i64(), &again["cards"]), (Some(2), &r["cards"]));
    }

    #[test]
    fn a_changed_ticket_re_asks_only_the_task_notes() {
        let d = Dir::new();
        let (c, t) = setup(&d);
        summarise_with(&c, &fake(&d, OK), &args(&t), T).unwrap();
        c.execute("UPDATE tickets SET body='It crashes' WHERE key=?", [&t]).unwrap();
        let bin =
            fake(&d, r#"echo '{"structured_output":{"cards":[{"id":"c0","task":"Crashes here."},{"id":"c1"}]}}'"#);
        let r = summarise_with(&c, &bin, &args(&t), T).unwrap();
        assert_eq!(calls(&d), 2);
        assert!(stdin(&d).contains("[give task only]") && !stdin(&d).contains("give what"));
        let cards = r["cards"].as_array().unwrap();
        assert_eq!(
            (cards[0]["what"].as_str(), cards[0]["task"].as_str()),
            (Some("Lists tickets."), Some("Crashes here."))
        );
        assert!(cards[1]["task"].is_null());
        summarise_with(&c, &bin, &args(&t), T).unwrap();
        assert_eq!(calls(&d), 2, "the new notes are cached");
    }

    #[test]
    fn only_the_uncached_cards_are_sent() {
        let d = Dir::new();
        let (c, _) = setup(&d);
        let one = json!({"symbol": "recent", "cards": [{"id": "c0", "relation": "r", "code": "A"}]});
        summarise_with(
            &c,
            &fake(&d, r#"echo '{"structured_output":{"cards":[{"id":"c0","what":"A does."}]}}'"#),
            &one,
            T,
        )
        .unwrap();
        let two = json!({"symbol": "recent", "cards": [{"id": "c7", "relation": "r", "code": "A"}, {"id": "c8", "relation": "r", "code": "B"}]});
        let bin = fake(&d, r#"echo '{"structured_output":{"cards":[{"id":"c8","what":"B does."}]}}'"#);
        let r = summarise_with(&c, &bin, &two, T).unwrap();
        assert!(!stdin(&d).contains("id=c7") && stdin(&d).contains("id=c8") && stdin(&d).contains("no ticket"));
        assert_eq!(r["cached"], 1);
        assert_eq!(
            (r["cards"][0]["what"].as_str(), r["cards"][1]["what"].as_str()),
            (Some("A does."), Some("B does."))
        );
    }

    #[test]
    fn a_reply_without_cards_errors_and_caches_nothing() {
        let d = Dir::new();
        let (c, t) = setup(&d);
        for reply in ["echo 'not json'", r#"echo '{"result":"sorry"}'"#, "echo oops >&2; exit 3"] {
            assert!(summarise_with(&c, &fake(&d, reply), &args(&t), T).is_err(), "{reply}");
        }
        let n: i64 = c.query_row("SELECT COUNT(*) FROM lane_cache", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 0);
        assert!(summarise_with(&c, "unused", &json!({"symbol": "s"}), T).is_err());
    }
}
