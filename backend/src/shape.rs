//! Shape: a planning chat that ends in a filed task. Claude proposes a `TASK` block; `shape.file` parses the
//! newest turn's block and writes the ticket and its ladder, so Claude never touches the database itself.
use crate::acp::StartArgs;
use crate::ctx::Ctx;
use crate::tickets;
use crate::tools::{opt_str, str_arg};
use anyhow::{anyhow, bail, Result};
use rusqlite::{Connection, OptionalExtension};
use serde_json::{json, Map, Value};

/// The first message of a Shape session (the user's own words follow it).
pub const BRIEF: &str = "You are shaping a piece of work with a senior Java developer who is learning Rust. Find out what we want to build: \
ask short questions one at a time, push back on scope, and say what you would leave out. Do not write code and do not edit files.\n\
When the goal is clear (at once, if the first message already makes it clear), propose the task as one block in exactly this format:\n\
TASK\n\
Title: <short title>\n\
Goal: <one or two sentences>\n\
Scope: <what is in>\n\
Rejected: <what we decided to leave out, and why>\n\
Ladder:\n\
1. <unit title> | red: <the failing test to write, or a research question> | card: <one line: what to learn, never the solution>\n\
(5 to 8 units of about 25 minutes, from the very basics; one new idea per unit, met through an error the learner triggers)";

#[derive(Debug, PartialEq)]
pub struct Rung {
    pub title: String,
    pub red: String,
    pub card: String,
}

#[derive(Debug, PartialEq)]
pub struct Task {
    pub title: String,
    pub goal: String,
    pub scope: String,
    pub rejected: String,
    pub ladder: Vec<Rung>,
}

const FIELDS: [&str; 5] = ["Title", "Goal", "Scope", "Rejected", "Ladder"];

/// The last `TASK` block of a reply. A field runs until the next field, so Rejected may list its items on the
/// lines below its label; ladder lines are `N. title | red: … | card: …` and each needs a `red:`.
pub fn parse(reply: &str) -> Result<Task> {
    let lines: Vec<&str> = reply.lines().collect();
    let at = lines
        .iter()
        .rposition(|l| l.trim().trim_matches(['*', '#', ' ']) == "TASK")
        .ok_or_else(|| anyhow!("the reply has no TASK block: ask Claude to write one in the TASK format"))?;
    let (mut text, mut ladder): (Map<String, Value>, Vec<Rung>) = (Map::new(), vec![]);
    let mut field: Option<&str> = None;
    for l in lines[at + 1..].iter().take_while(|l| !l.trim_start().starts_with("```")) {
        let t = l.trim();
        if let Some((name, rest)) = t.split_once(':').filter(|(n, _)| FIELDS.contains(n)) {
            field = FIELDS.iter().find(|f| **f == name).copied();
            text.insert(name.into(), json!(rest.trim()));
        } else if field == Some("Ladder") {
            let Some((n, body)) = t.split_once(['.', ')']).filter(|(n, _)| n.parse::<u32>().is_ok()) else { continue };
            let mut parts = body.split('|').map(str::trim);
            let title = parts.next().unwrap_or_default().to_string();
            let pick = |p: &[&str], k: &str| p.iter().find_map(|s| s.strip_prefix(k)).map(|s| s.trim().to_string());
            let rest: Vec<&str> = parts.collect();
            let red = pick(&rest, "red:").filter(|r| !r.is_empty());
            let card = pick(&rest, "card:").unwrap_or_default();
            let red = red.ok_or_else(|| anyhow!("ladder line {n} has no `red:`: {t}"))?;
            ladder.push(Rung { title, red, card });
        } else if let (Some(f), false) = (field, t.is_empty()) {
            let cur = text[f].as_str().unwrap_or_default();
            text[f] = json!(if cur.is_empty() { t.to_string() } else { format!("{cur}\n{t}") });
        }
    }
    let get = |k: &str| text.get(k).and_then(Value::as_str).unwrap_or_default().to_string();
    if get("Title").is_empty() {
        bail!("the TASK block has no Title");
    }
    if ladder.is_empty() {
        bail!("the TASK block has no Ladder lines (`1. title | red: … | card: …`)");
    }
    Ok(Task { title: get("Title"), goal: get("Goal"), scope: get("Scope"), rejected: get("Rejected"), ladder })
}

fn body(t: &Task) -> String {
    let field = |label: &str, v: &str| {
        if v.contains('\n') {
            format!("**{label}:**\n{v}")
        } else {
            format!("**{label}:** {v}")
        }
    };
    let ladder: Vec<String> =
        t.ladder.iter().map(|r| format!("- [ ] {} — red: {} — card: {}", r.title, r.red, r.card)).collect();
    format!(
        "{}\n\n{}\n\n{}\n\n## Ladder\n{}",
        field("Goal", &t.goal),
        field("Scope", &t.scope),
        field("Rejected", &t.rejected),
        ladder.join("\n")
    )
}

/// `shape.file`: files the newest turn's TASK block as the ticket and replaces the ticket's units with its
/// ladder. The red description is stored in each unit's `check_cmd`; `test_name` stays empty until a red test
/// exists (a unit with no `test_name` is not run automatically).
pub fn file(conn: &Connection, ticket: &str) -> Result<Value> {
    tickets::get(conn, ticket)?;
    let reply: Option<String> = conn
        .query_row("SELECT reply FROM acp_turns WHERE key=? ORDER BY id DESC LIMIT 1", [ticket], |r| r.get(0))
        .optional()?;
    let task = parse(&reply.ok_or_else(|| anyhow!("{ticket} has no Claude reply yet"))?)?;
    let body = body(&task);
    let tx = conn.unchecked_transaction()?;
    let fields = json!({"title": task.title, "body": body}).as_object().cloned().unwrap_or_default();
    tickets::update(&tx, ticket, &fields, None)?;
    tx.execute("DELETE FROM units WHERE ticket=?", [ticket])?;
    let units = task
        .ladder
        .iter()
        .map(|r| {
            crate::units::add(&tx, &json!({"ticket": ticket, "title": r.title, "card": r.card, "check_cmd": r.red}))
        })
        .collect::<Result<Vec<_>>>()?;
    tx.commit()?;
    Ok(json!({"ticket": ticket, "title": task.title, "body": body, "units": units}))
}

/// `shape.start`: files a ticket in the project and starts its Claude session with the brief and the user's first
/// message. The brief is a briefing turn, so the chat shows only what the user wrote.
pub fn start(ctx: &Ctx, a: &Value) -> Result<Value> {
    let first = str_arg(a, "first")?;
    let mut add = json!({"project": str_arg(a, "project")?, "title": "Shape: new ladder"});
    if let Some(r) = opt_str(a, "repo") {
        add["repo"] = json!(r);
    }
    let key = crate::tools::call(ctx, "ticket.add", add)?["key"]
        .as_str()
        .map(String::from)
        .ok_or_else(|| anyhow!("no ticket key"))?;
    let prompt = format!("{BRIEF}\n\nThe user: {first}");
    let args = StartArgs { prompt: Some(prompt), shown: Some(first), briefing: true, ..Default::default() };
    crate::acp::block_on(ctx.hub()?.start(&key, args))??;
    Ok(json!({"key": key}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::acp::fake::{chunk, Fake};
    use crate::acp::Hub;
    use crate::db::tempdir::Dir;
    use crate::tmux::Tmux;
    use crate::tools::call;

    const BLOCK: &str = "Here is what I would file.\n\nTASK\nTitle: Parse a header\nGoal: Read the first line.\nScope: one function\nRejected:\n- streaming\n- a CLI, later\nLadder:\n1. Read a line | red: reads_a_line | card: str::lines\n2) Split it | red: which split fits? | card: split_once\n(5 to 8 units)\n";

    #[test]
    fn a_field_runs_until_the_next_field_and_rejected_takes_the_lines_below() {
        let t = parse(BLOCK).unwrap();
        assert_eq!(
            (t.title.as_str(), t.goal.as_str(), t.scope.as_str()),
            ("Parse a header", "Read the first line.", "one function")
        );
        assert_eq!(t.rejected, "- streaming\n- a CLI, later");
        assert_eq!(
            t.ladder,
            vec![
                Rung { title: "Read a line".into(), red: "reads_a_line".into(), card: "str::lines".into() },
                Rung { title: "Split it".into(), red: "which split fits?".into(), card: "split_once".into() },
            ]
        );
        assert!(body(&t).contains("**Rejected:**\n- streaming\n- a CLI, later\n\n## Ladder\n- [ ] Read a line — red: reads_a_line — card: str::lines"));
        // the last block wins, and a closing fence ends it
        let two = format!("TASK\nTitle: Old\nLadder:\n1. x | red: y | card: z\n\n{BLOCK}```\nafter");
        assert_eq!(parse(&two).unwrap().title, "Parse a header");
    }

    #[test]
    fn a_missing_block_or_a_bad_ladder_errors_clearly() {
        let e = parse("I think we should start with the lexer.").unwrap_err().to_string();
        assert!(e.contains("no TASK block"), "{e}");
        let e = parse("TASK\nTitle: T\nLadder:\n1. ok | red: r | card: c\n2. no check | card: c\n")
            .unwrap_err()
            .to_string();
        assert!(e.contains("ladder line 2 has no `red:`"), "{e}");
        let e = parse("TASK\nTitle: T\nLadder:\n1. blank | red: | card: c\n").unwrap_err().to_string();
        assert!(e.contains("ladder line 1 has no `red:`"), "{e}");
        assert!(parse("TASK\nTitle: T\nGoal: g\nLadder:\n").unwrap_err().to_string().contains("no Ladder"));
        assert!(parse("TASK\nGoal: g\nLadder:\n1. a | red: b | card: c").unwrap_err().to_string().contains("no Title"));
    }

    fn setup() -> (Dir, Ctx, Fake, Arc<Hub>) {
        let d = Dir::new();
        let ctx = Ctx::for_test(d.path(), Tmux::private("shape-unit"));
        let fake = Fake::default();
        let hub = Hub::new(ctx.clone(), fake.spawn());
        ctx.db().unwrap().execute("INSERT INTO repos(name,path) VALUES('demo','/tmp')", []).unwrap();
        (d, ctx, fake, hub)
    }
    use std::sync::Arc;

    #[tokio::test]
    async fn start_files_a_ticket_and_sends_the_brief_but_shows_the_first_message() {
        let (_d, ctx, fake, _hub) = setup();
        fake.configure(|c| c.updates = vec![chunk(BLOCK)]);
        let c = ctx.clone();
        let r = tokio::task::spawn_blocking(move || {
            call(&c, "shape.start", json!({"first": "parse headers", "project": "P", "repo": "demo"}))
        })
        .await
        .unwrap()
        .unwrap();
        let key = r["key"].as_str().unwrap().to_string();
        let sent = fake.params("session/prompt");
        let text = sent[0]["prompt"][0]["text"].as_str().unwrap();
        assert!(text.starts_with("You are shaping a piece of work") && text.ends_with("The user: parse headers"));
        for _ in 0..300 {
            if ctx.hub().unwrap().view(&key).unwrap()["state"] == "turn"
                && ctx.hub().unwrap().last_turn(&key).unwrap() > 0
            {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(10)).await;
        }
        let shown: Option<String> =
            ctx.db().unwrap().query_row("SELECT shown FROM acp_turns WHERE key=?", [&key], |r| r.get(0)).unwrap();
        assert_eq!(shown.as_deref(), Some("parse headers"));
        // file it: ticket title and body, and the units replaced
        let c = ctx.clone();
        let k = key.clone();
        crate::units::add(&ctx.db().unwrap(), &json!({"ticket": key, "title": "stale"})).unwrap();
        let f =
            tokio::task::spawn_blocking(move || call(&c, "shape.file", json!({"ticket": k}))).await.unwrap().unwrap();
        assert_eq!(f["title"], "Parse a header");
        let conn = ctx.db().unwrap();
        let t = tickets::get(&conn, &key).unwrap();
        assert_eq!(t.title, "Parse a header");
        assert!(
            t.body.starts_with("**Goal:** Read the first line.") && t.body.contains("- [ ] Split it"),
            "{}",
            t.body
        );
        let units = crate::units::list(&conn, &key).unwrap();
        let titles: Vec<&str> = units.iter().map(|u| u["title"].as_str().unwrap()).collect();
        assert_eq!(titles, ["Read a line", "Split it"]);
        assert_eq!(
            (units[0]["check_cmd"].as_str(), units[0]["card"].as_str(), units[0]["test_name"].as_str()),
            (Some("reads_a_line"), Some("str::lines"), Some(""))
        );
        // a new reply without a block leaves the filing alone and says so
        conn.execute(
            "INSERT INTO acp_turns(key,kind,started,ended,prompt,reply) VALUES(?, 'user','x','y','p','no block here')",
            [&key],
        )
        .unwrap();
        let e = file(&conn, &key).unwrap_err().to_string();
        assert!(e.contains("no TASK block"), "{e}");
        assert_eq!(crate::units::list(&conn, &key).unwrap().len(), 2);
    }
}
