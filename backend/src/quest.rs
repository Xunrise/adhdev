//! Quest and adventure acceptance: the quest giver's offers become tickets. Each acceptance is one
//! transaction (all or nothing) and records prep XP through `focus::prep`.
use crate::ctx::Ctx;
use crate::util::{Conflict, NotFound};
use crate::{acp, focus, projects, tickets};
use anyhow::{anyhow, bail, Result};
use rusqlite::Connection;
use serde_json::{json, Map, Value};

/// A quest as offered: title, why and checkable subtasks; `key` names an existing ticket to groom.
struct Quest {
    key: Option<String>,
    title: String,
    why: String,
    objectives: Vec<String>,
}

fn text(v: &Value, k: &str) -> String {
    v[k].as_str().unwrap_or_default().trim().to_string()
}

/// `KEY-12: title` -> (Some(KEY-12), title).
fn split_key(title: &str) -> (Option<String>, String) {
    if let Some((k, rest)) = title.split_once(':') {
        let (p, n) = k.trim().split_once('-').unwrap_or(("", ""));
        if (2..=5).contains(&p.len())
            && p.chars().all(|c| c.is_ascii_uppercase())
            && !n.is_empty()
            && n.chars().all(|c| c.is_ascii_digit())
        {
            return (Some(k.trim().to_string()), rest.trim().to_string());
        }
    }
    (None, title.trim().to_string())
}

fn parse_quest(v: &Value) -> Result<Quest> {
    let (k, title) = split_key(&text(v, "title"));
    let key = Some(text(v, "key")).filter(|s| !s.is_empty()).or(k);
    if title.is_empty() {
        bail!("title required");
    }
    let objectives: Vec<String> = v["objectives"]
        .as_array()
        .ok_or_else(|| anyhow!("objectives must be a list"))?
        .iter()
        .filter_map(Value::as_str)
        .map(|s| s.trim().trim_start_matches(['-', '*']).trim().trim_start_matches("[ ]").trim().to_string())
        .filter(|s| !s.is_empty())
        .collect();
    if objectives.is_empty() {
        bail!("a quest needs at least one objective");
    }
    Ok(Quest { key, title, why: text(v, "why"), objectives })
}

fn checklist(q: &Quest) -> String {
    q.objectives.iter().map(|o| format!("- [ ] {o}")).collect::<Vec<_>>().join("\n")
}

/// Appends a block to a ticket's body.
fn append_body(conn: &Connection, key: &str, block: &str) -> Result<()> {
    let t = tickets::get(conn, key)?;
    if matches!(t.status.as_str(), "done" | "canceled") {
        bail!(Conflict(format!("{key} is {}", t.status)));
    }
    let body = if t.body.trim().is_empty() { block.to_string() } else { format!("{}\n\n{block}", t.body.trim_end()) };
    let mut f = Map::new();
    f.insert("body".into(), json!(body));
    tickets::update(conn, key, &f, None)?;
    Ok(())
}

fn join(parts: &[&str]) -> String {
    parts.iter().filter(|p| !p.is_empty()).copied().collect::<Vec<_>>().join("\n")
}

struct Creator<'a> {
    conn: &'a Connection,
    project: Option<String>,
}

impl Creator<'_> {
    fn create(&self, title: &str, body: String, blocked_by: Option<String>) -> Result<String> {
        let project = self.project.clone().ok_or_else(|| anyhow!("project required to create a ticket"))?;
        if !projects::exists(self.conn, &project)? {
            bail!(NotFound(format!("no project {project}")));
        }
        let repo = projects::main_repo(self.conn, &project)?.ok_or_else(|| anyhow!("project {project} has no repo"))?;
        tickets::create(
            self.conn,
            tickets::NewTicket {
                repo,
                title: title.into(),
                body,
                project: Some(project),
                blocked_by,
                ..Default::default()
            },
        )
    }
}

fn project_of(conn: &Connection, a: &Value, key: Option<&str>) -> Result<Option<String>> {
    match Some(text(a, "project")).filter(|s| !s.is_empty()) {
        Some(p) => Ok(Some(p)),
        None => Ok(match key {
            Some(k) => tickets::get(conn, k)?.project,
            None => None,
        }),
    }
}

/// `quest.accept`: a keyed quest grooms its ticket, an unkeyed one becomes a ticket in `project`.
pub fn accept_quest(ctx: &Ctx, a: &Value) -> Result<Value> {
    let q = parse_quest(a.get("offer").filter(|o| o.is_object()).unwrap_or(a))?;
    let conn = ctx.db()?;
    let tx = conn.unchecked_transaction()?;
    let block = join(&[&q.why, &checklist(&q)]);
    let (key, created) = match &q.key {
        Some(k) => (k.clone(), false),
        None => {
            let c = Creator { conn: &tx, project: project_of(&tx, a, None)? };
            (c.create(&q.title, block.clone(), None)?, true)
        }
    };
    if !created {
        append_body(&tx, &key, &block)?;
    }
    let prep = focus::prep(&tx, ctx.now(), 0.0, q.objectives.len() as i64, i64::from(!created), 0)?;
    tx.commit()?;
    Ok(json!({"key": key, "created": created, "objectives": q.objectives.len(), "prep": prep}))
}

/// `adventure.accept`: a parent ticket and one ticket per quest, each blocked by the previous one.
pub fn accept_adventure(ctx: &Ctx, a: &Value) -> Result<Value> {
    let o = a.get("offer").filter(|o| o.is_object()).unwrap_or(a);
    let (pk, title) = split_key(&text(o, "title"));
    let parent_key = Some(text(o, "key")).filter(|s| !s.is_empty()).or(pk);
    if title.is_empty() {
        bail!("title required");
    }
    let quests = o["quests"].as_array().ok_or_else(|| anyhow!("quests must be a list"))?;
    if quests.is_empty() {
        bail!("an adventure needs at least one quest");
    }
    let quests: Vec<Quest> = quests.iter().map(parse_quest).collect::<Result<_>>()?;
    let goal = text(o, "goal");
    let conn = ctx.db()?;
    let tx = conn.unchecked_transaction()?;
    let c = Creator { conn: &tx, project: project_of(&tx, a, parent_key.as_deref())? };
    let mut groomed = 0;
    let parent = match &parent_key {
        Some(k) => {
            tickets::get(&tx, k)?;
            groomed += 1;
            k.clone()
        }
        None => c.create(&format!("Adventure: {title}"), goal.clone(), None)?,
    };
    let n = quests.len();
    let mut keys: Vec<String> = Vec::new();
    for (i, q) in quests.iter().enumerate() {
        let body = join(&[&format!("Step {}/{n} of adventure {parent}: {}", i + 1, q.title), &q.why, &checklist(q)]);
        let prev = keys.last().cloned();
        let key = match &q.key {
            Some(k) => {
                append_body(&tx, k, &body)?;
                let mut f = Map::new();
                f.insert("blocked_by".into(), json!(prev.clone().unwrap_or_default()));
                tickets::update(&tx, k, &f, None)?;
                groomed += 1;
                k.clone()
            }
            None => c.create(&q.title, body, prev)?,
        };
        keys.push(key);
    }
    let chain = keys
        .iter()
        .zip(&quests)
        .enumerate()
        .map(|(i, (k, q))| format!("{}. {k} {}", i + 1, q.title))
        .collect::<Vec<_>>()
        .join("\n");
    let block = join(&[if parent_key.is_some() { &goal } else { "" }, &format!("Quest chain:\n{chain}")]);
    append_body(&tx, &parent, &block)?;
    let subtasks = quests.iter().map(|q| q.objectives.len() as i64).sum();
    let prep = focus::prep(&tx, ctx.now(), 0.0, subtasks, groomed, n as i64)?;
    tx.commit()?;
    Ok(json!({"parent": parent, "keys": keys, "first": keys[0], "prep": prep}))
}

/// `quest.start`: the quest giver session of a project (`quest:home` without one). A running one is reused.
pub fn start(ctx: &Ctx, project: Option<&str>, minutes: Option<f64>) -> Result<Value> {
    if minutes.is_some_and(|m| m <= 0.0) {
        bail!("minutes must be positive");
    }
    let key = format!("{}{}", acp::QUEST_PREFIX, project.unwrap_or("home"));
    let hub = ctx.hub()?;
    acp::block_on(hub.start(&key, acp::StartArgs { minutes, ..Default::default() }))?
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::tempdir::Dir;
    use crate::tmux::Tmux;

    fn setup() -> (Dir, Ctx) {
        let d = Dir::new();
        let c = Ctx::for_test(d.path(), Tmux::private("quest"));
        projects::set_repo(&c.db().unwrap(), "P", "wishlang").unwrap();
        (d, c)
    }

    fn body(c: &Ctx, k: &str) -> String {
        tickets::get(&c.db().unwrap(), k).unwrap().body
    }

    fn pending(c: &Ctx) -> i64 {
        focus::prep(&c.db().unwrap(), c.now(), 0.0, 0, 0, 0).unwrap()["pending"].as_i64().unwrap()
    }

    #[test]
    fn a_keyed_quest_grooms_its_ticket_and_an_unkeyed_one_creates_one() {
        let (_d, c) = setup();
        let conn = c.db().unwrap();
        let k = tickets::create(
            &conn,
            tickets::NewTicket {
                repo: "wishlang".into(),
                title: "t".into(),
                body: "old".into(),
                project: Some("P".into()),
                ..Default::default()
            },
        )
        .unwrap();
        let r =
            accept_quest(&c, &json!({"title": format!("{k}: parse"), "why": "needed", "objectives": ["- [ ] a", "b"]}))
                .unwrap();
        assert_eq!(
            (r["key"].as_str(), r["created"].as_bool(), r["prep"]["xp"].as_i64()),
            (Some(k.as_str()), Some(false), Some(20))
        );
        assert_eq!(body(&c, &k), "old\n\nneeded\n- [ ] a\n- [ ] b");
        let r = accept_quest(&c, &json!({"offer": {"title": "new", "why": "w", "objectives": ["x"]}, "project": "P"}))
            .unwrap();
        assert_eq!((r["created"].as_bool(), r["prep"]["xp"].as_i64()), (Some(true), Some(5)));
        let n = r["key"].as_str().unwrap();
        assert_eq!(
            (tickets::get(&conn, n).unwrap().project.as_deref(), body(&c, n)),
            (Some("P"), "w\n- [ ] x".to_string())
        );
        assert_eq!(pending(&c), 25, "5 per subtask x3, 10 for the groomed ticket");
    }

    #[test]
    fn an_adventure_chains_its_quests_under_a_parent() {
        let (_d, c) = setup();
        let offer = json!({"title": "Ship it", "goal": "all of it", "quests": [
            {"title": "one", "why": "first", "objectives": ["a", "b"]},
            {"title": "two", "why": "second", "objectives": ["c"]}]});
        let r = accept_adventure(&c, &json!({"offer": offer, "project": "P"})).unwrap();
        let keys: Vec<&str> = r["keys"].as_array().unwrap().iter().map(|k| k.as_str().unwrap()).collect();
        assert_eq!((keys.len(), r["first"].as_str()), (2, Some(keys[0])));
        let conn = c.db().unwrap();
        let parent = r["parent"].as_str().unwrap();
        let p = tickets::get(&conn, parent).unwrap();
        assert_eq!(p.title, "Adventure: Ship it");
        assert_eq!(p.body, format!("all of it\n\nQuest chain:\n1. {} one\n2. {} two", keys[0], keys[1]));
        let (q1, q2) = (tickets::get(&conn, keys[0]).unwrap(), tickets::get(&conn, keys[1]).unwrap());
        assert_eq!((q1.blocked_by, q2.blocked_by.as_deref()), (None, Some(keys[0])));
        assert_eq!(q1.body, format!("Step 1/2 of adventure {parent}: one\nfirst\n- [ ] a\n- [ ] b"));
        assert_eq!(pending(&c), 3 * 5 + 2 * 15);
        // a keyed parent is groomed, not created
        let r = accept_adventure(
            &c,
            &json!({"title": format!("{parent}: again"), "goal": "g", "quests": [{"title": "x", "objectives": ["y"]}]}),
        )
        .unwrap();
        assert_eq!(r["parent"], parent);
        assert_eq!(
            tickets::get(&conn, r["keys"][0].as_str().unwrap()).unwrap().project.as_deref(),
            Some("P"),
            "inherits the parent's project"
        );
    }

    #[test]
    fn a_failure_rolls_everything_back() {
        let (_d, c) = setup();
        let conn = c.db().unwrap();
        let count = || conn.query_row("SELECT count(*) FROM tickets", [], |r| r.get::<_, i64>(0)).unwrap();
        // unknown project
        let e = accept_adventure(
            &c,
            &json!({"title": "A", "project": "NOPE", "quests": [{"title": "x", "objectives": ["y"]}]}),
        )
        .unwrap_err();
        assert!(e.downcast_ref::<NotFound>().is_some());
        // the second quest grooms a ticket that does not exist: the parent and first quest vanish
        let q = json!([{"title": "x", "objectives": ["y"]}, {"title": "z", "key": "NOPE-9", "objectives": ["y"]}]);
        assert!(accept_adventure(&c, &json!({"title": "A", "project": "P", "quests": q})).is_err());
        assert!(accept_quest(&c, &json!({"title": "x", "objectives": []})).is_err());
        assert!(accept_quest(&c, &json!({"title": "x", "objectives": ["y"]})).is_err(), "no project");
        assert_eq!((count(), pending(&c)), (0, 0));
    }
}
