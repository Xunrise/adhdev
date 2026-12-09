//! The route of a session: its turns folded into steers, legs, gates and evidence, for the app's canvas.
//! What changed comes from git (subagents edit through Bash, so tool calls miss their edits).

use crate::acp::view::{self, Change};
use crate::tickets;
use crate::util::git;
use anyhow::Result;
use rusqlite::{params, Connection, OptionalExtension};
use serde::Serialize;
use std::collections::{BTreeMap, BTreeSet, HashMap};

/// The commit `cwd` is on; `None` outside a git repo, before the first commit, or on any error.
pub fn head(cwd: &str) -> Option<String> {
    Some(git(cwd, &["rev-parse", "HEAD"])).filter(|h| !h.is_empty())
}

/// Files with uncommitted changes (tracked edits and new files). Same set as `git status --porcelain`.
pub fn dirty(cwd: &str) -> Vec<String> {
    let mut f: Vec<String> = git(cwd, &["diff", "--name-only", "HEAD"]).lines().map(String::from).collect();
    f.extend(git(cwd, &["ls-files", "--others", "--exclude-standard"]).lines().map(String::from));
    f
}

/// Files a turn changed: committed between its two heads, plus what it left uncommitted.
pub fn files(cwd: &str, before: &str, after: &str, dirty: &[String]) -> Vec<String> {
    let mut f: BTreeSet<String> = git(cwd, &["diff", "--name-only", before, after]).lines().map(String::from).collect();
    f.extend(dirty.iter().cloned());
    f.into_iter().collect()
}

/// Area -> changed files: the top-level folder (`.` for files at the root). When one folder holds more than half
/// the files it is split one level deeper.
// ponytail: the split is one level and one folder; deeper splits (backend/src/acp) wait until a repo needs them.
pub fn areas(files: &[String]) -> BTreeMap<String, usize> {
    let top = |f: &str| f.split_once('/').map(|(t, _)| t.to_string());
    let mut per: HashMap<String, usize> = HashMap::new();
    for t in files.iter().filter_map(|f| top(f)) {
        *per.entry(t).or_default() += 1;
    }
    let big = per.into_iter().find(|(_, n)| n * 2 > files.len()).map(|(t, _)| t);
    let mut out = BTreeMap::new();
    for f in files {
        let area = match (top(f), &big) {
            (Some(t), Some(b)) if &t == b => {
                let mut p = f.splitn(3, '/');
                match (p.next(), p.next(), p.next()) {
                    (Some(a), Some(b), Some(_)) => format!("{a}/{b}"),
                    _ => t,
                }
            }
            (Some(t), _) => t,
            (None, _) => ".".into(),
        };
        *out.entry(area).or_default() += 1;
    }
    out
}

#[derive(Debug, Clone)]
pub struct TurnRow {
    pub id: i64,
    pub kind: String,
    pub started: String,
    pub ended: String,
    pub prompt: String,
    pub shown: Option<String>,
    pub reply: String,
}

#[derive(Debug, Clone)]
pub struct EventRow {
    pub id: i64,
    pub kind: String,
    pub text: String,
    pub at: String,
}

#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct Node {
    pub id: String,
    /// `steer`, `gate`, `leg`, `ev`, or `branch` (a session branched off this one; `key` is its ticket).
    pub kind: &'static str,
    pub turn: Option<i64>,
    pub at: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub headline: Option<String>,
    /// A leg's `so far:` line: what the stretch of work up to it is about.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub so_far: Option<String>,
    /// The ticket phase (proto, spec, plan, build, ship) the node happened in, when the ticket logged phase changes.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub phase: Option<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub changes: Vec<Change>,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub areas: BTreeMap<String, usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub started: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ended: Option<String>,
    /// An `ev` node's outcome: `ok` or `found`.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ev: Option<&'static str>,
    /// A `branch` node's child ticket and the headlines of its legs.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub key: Option<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub legs: Vec<String>,
    /// In a branch's route: a step of the parent, before the branch point.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub inherited: bool,
}

#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct Edge {
    pub from: String,
    pub to: String,
    /// `route`, `unasked` (into a leg that was all unrequested), `evidence` (a leg to what backs it) or `branch`
    /// (from the branch point to a branch, and in a branch from its inherited steps to its own).
    pub kind: &'static str,
}

#[derive(Debug, Clone, Default, Serialize, PartialEq)]
pub struct Route {
    pub nodes: Vec<Node>,
    pub edges: Vec<Edge>,
    /// The ticket this session branched from.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub parent: Option<String>,
}

/// Same rule as the app's route strip.
fn is_gate(text: &str) -> bool {
    let t = text.trim().to_lowercase();
    ["feels right", "write them", "approve", "ship it"].iter().any(|g| t.starts_with(g))
}

fn node(id: String, kind: &'static str, turn: Option<i64>, at: &str) -> Node {
    Node {
        id,
        kind,
        turn,
        at: at.into(),
        text: None,
        headline: None,
        so_far: None,
        phase: None,
        changes: vec![],
        areas: BTreeMap::new(),
        started: None,
        ended: None,
        ev: None,
        key: None,
        legs: vec![],
        inherited: false,
    }
}

/// The ticket's phase changes as (when, from, to), from its `phase` events (`a → b`, `none` for no phase).
fn phase_changes(events: &[EventRow]) -> Vec<(&str, Option<String>, Option<String>)> {
    let p = |s: &str| Some(s.trim().to_string()).filter(|s| s != "none");
    events
        .iter()
        .filter(|e| e.kind == "phase")
        .filter_map(|e| e.text.split_once('→').map(|(a, b)| (e.at.as_str(), p(a), p(b))))
        .collect()
}

/// The phase at `at`: before the first change it is that change's `from`.
fn phase_at(changes: &[(&str, Option<String>, Option<String>)], at: &str) -> Option<String> {
    let mut cur = changes.first().and_then(|c| c.1.clone());
    for (when, _, to) in changes {
        if *when <= at {
            cur = to.clone();
        } else {
            break;
        }
    }
    cur
}

/// The route as a pure fold. `turns` oldest first; `footprints` by turn id; `events` are the ticket's.
/// The spine (route edges) is steers, gates, legs, found-evidence and ticket events in time order; the
/// `checked:` evidence of a leg hangs off it with an evidence edge.
pub fn build(turns: &[TurnRow], footprints: &HashMap<i64, BTreeMap<String, usize>>, events: &[EventRow]) -> Route {
    // (is on the spine, node, leg id for an evidence edge)
    let mut items: Vec<(bool, Node, Option<String>, bool)> = vec![];
    for t in turns {
        let said = if t.kind == "seed" { t.shown.as_deref() } else { Some(t.shown.as_deref().unwrap_or(&t.prompt)) };
        if let Some(said) = said.map(str::trim).filter(|s| !s.is_empty()) {
            let mut n =
                node(format!("s{}", t.id), if is_gate(said) { "gate" } else { "steer" }, Some(t.id), &t.started);
            n.text = Some(said.into());
            items.push((true, n, None, false));
        }
        let Some(c) = view::changes(&t.reply) else { continue };
        let leg_id = format!("l{}", t.id);
        for (i, ch) in c.changes.iter().filter(|c| c.found).enumerate() {
            let mut n = node(format!("f{}-{i}", t.id), "ev", Some(t.id), &t.ended);
            (n.text, n.ev) = (Some(ch.text.clone()), Some("found"));
            items.push((true, n, None, false));
        }
        let mut n = node(leg_id.clone(), "leg", Some(t.id), &t.ended);
        n.headline = Some(c.headline);
        n.so_far = c.so_far;
        n.areas = footprints.get(&t.id).cloned().unwrap_or_default();
        (n.started, n.ended) = (Some(t.started.clone()), Some(t.ended.clone()));
        let unasked = !c.changes.is_empty() && c.changes.iter().all(|c| c.unasked);
        n.changes = c.changes;
        items.push((true, n, None, unasked));
        for (i, x) in c.checked.iter().enumerate() {
            let mut n = node(format!("c{}-{i}", t.id), "ev", Some(t.id), &t.ended);
            (n.text, n.ev) = (Some(x.clone()), Some("ok"));
            items.push((false, n, Some(leg_id.clone()), false));
        }
    }
    for e in events.iter().filter(|e| matches!(e.kind.as_str(), "comment" | "close" | "closed")) {
        let mut n = node(format!("e{}", e.id), "ev", None, &e.at);
        (n.text, n.ev) = (Some(e.text.clone()), Some("ok"));
        items.push((true, n, None, false));
    }
    // by time; the sort is stable, so a turn's own nodes keep their order
    items.sort_by(|a, b| a.1.at.cmp(&b.1.at));
    let phases = phase_changes(events);
    let mut r = Route::default();
    let mut prev: Option<String> = None;
    for (spine, mut n, hangs_off, unasked) in items {
        n.phase = phase_at(&phases, &n.at);
        if let Some(leg) = hangs_off {
            r.edges.push(Edge { from: leg, to: n.id.clone(), kind: "evidence" });
        } else if spine {
            if let Some(p) = &prev {
                r.edges.push(Edge {
                    from: p.clone(),
                    to: n.id.clone(),
                    kind: if unasked { "unasked" } else { "route" },
                });
            }
            prev = Some(n.id.clone());
        }
        r.nodes.push(n);
    }
    r
}

/// A session's own turns as a route.
fn own(conn: &Connection, key: &str) -> Result<Route> {
    let cwd: Option<String> =
        conn.query_row("SELECT cwd FROM acp_sessions WHERE key=?", [key], |r| r.get(0)).optional()?;
    let mut st = conn.prepare(
        "SELECT id, kind, started, ended, prompt, shown, reply, head_before, head_after, dirty
         FROM acp_turns WHERE key=? ORDER BY id",
    )?;
    let mut turns = vec![];
    let mut prints = HashMap::new();
    for row in st.query_map([key], |r| {
        let t = TurnRow {
            id: r.get(0)?,
            kind: r.get(1)?,
            started: r.get(2)?,
            ended: r.get(3)?,
            prompt: r.get(4)?,
            shown: r.get(5)?,
            reply: r.get(6)?,
        };
        Ok((t, r.get::<_, Option<String>>(7)?, r.get::<_, Option<String>>(8)?, r.get::<_, Option<String>>(9)?))
    })? {
        let (t, before, after, dirty) = row?;
        if let (Some(cwd), Some(b), Some(a)) = (&cwd, before, after) {
            let dirty: Vec<String> = dirty.and_then(|d| serde_json::from_str(&d).ok()).unwrap_or_default();
            prints.insert(t.id, areas(&files(cwd, &b, &a, &dirty)));
        }
        turns.push(t);
    }
    let events = conn
        .prepare("SELECT id, kind, text, at FROM events WHERE ticket=? ORDER BY id")?
        .query_map(params![key], |r| Ok(EventRow { id: r.get(0)?, kind: r.get(1)?, text: r.get(2)?, at: r.get(3)? }))?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    Ok(build(&turns, &prints, &events))
}

/// The stored route of a session; empty for a key that never ran. A branch's route starts with its parent's steps up
/// to the branch point (`inherited`); the parent's route holds a `branch` node for each branch off it.
// ponytail: one level: a branch of a branch inherits its parent's own steps, not the grandparent's.
pub fn for_key(conn: &Connection, key: &str) -> Result<Route> {
    let mut r = own(conn, key)?;
    let parent: Option<(Option<String>, Option<i64>)> = conn
        .query_row("SELECT parent_key, parent_turn FROM acp_sessions WHERE key=?", [key], |r| {
            Ok((r.get(0)?, r.get(1)?))
        })
        .optional()?;
    if let Some((Some(pk), Some(pt))) = parent {
        let ended: Option<String> =
            conn.query_row("SELECT ended FROM acp_turns WHERE id=?", [pt], |r| r.get(0)).optional()?;
        let up = own(conn, &pk)?;
        let mut nodes: Vec<Node> = up
            .nodes
            .into_iter()
            .filter(|n| n.turn.map_or(ended.as_ref().is_some_and(|e| n.at <= *e), |t| t <= pt))
            .map(|n| Node { inherited: true, ..n })
            .collect();
        let ids: BTreeSet<&str> = nodes.iter().map(|n| n.id.as_str()).collect();
        let mut edges: Vec<Edge> =
            up.edges.iter().filter(|e| ids.contains(e.from.as_str()) && ids.contains(e.to.as_str())).cloned().collect();
        let hung: BTreeSet<&str> = edges.iter().filter(|e| e.kind == "evidence").map(|e| e.to.as_str()).collect();
        if let (Some(tail), Some(first)) = (nodes.iter().rev().find(|n| !hung.contains(n.id.as_str())), r.nodes.first())
        {
            edges.push(Edge { from: tail.id.clone(), to: first.id.clone(), kind: "branch" });
        }
        nodes.append(&mut r.nodes);
        r.nodes = nodes;
        r.parent = Some(pk);
        r.edges.splice(0..0, edges);
    }
    let mut st =
        conn.prepare("SELECT key, parent_turn, started FROM acp_sessions WHERE parent_key=? ORDER BY started")?;
    let kids = st
        .query_map([key], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?, r.get::<_, String>(2)?)))?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    for (child, turn, started) in kids {
        // hangs off the leg of that turn, else what the turn said, else the last step before it
        let at_turn: Vec<&Node> = r.nodes.iter().filter(|n| n.turn == Some(turn) && !n.inherited).collect();
        let Some(from) = at_turn
            .iter()
            .find(|n| n.kind == "leg")
            .or(at_turn.first())
            .or(r.nodes.iter().rfind(|n| n.turn.is_some_and(|t| t < turn)).as_ref())
            .map(|n| n.id.clone())
        else {
            continue;
        };
        let theirs = own(conn, &child)?;
        let mut n = node(format!("b{child}"), "branch", Some(turn), &started);
        n.text = tickets::find(conn, &child)?.map(|t| t.title).or_else(|| Some(child.clone()));
        n.legs = theirs.nodes.iter().filter(|n| n.kind == "leg").filter_map(|n| n.headline.clone()).collect();
        n.phase = theirs.nodes.iter().rev().find_map(|n| n.phase.clone());
        n.key = Some(child);
        r.edges.push(Edge { from, to: n.id.clone(), kind: "branch" });
        r.nodes.push(n);
    }
    Ok(r)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::tempdir::Dir;

    fn sh(d: &std::path::Path, args: &[&str]) {
        let ok = std::process::Command::new("git")
            .args(["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"])
            .args(args)
            .current_dir(d)
            .output()
            .unwrap()
            .status
            .success();
        assert!(ok, "git {args:?}");
    }

    fn write(d: &std::path::Path, f: &str) {
        let p = d.join(f);
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(p, f).unwrap();
    }

    #[test]
    fn the_footprint_is_committed_plus_uncommitted_files_split_where_one_folder_dominates() {
        let d = Dir::new();
        let cwd = d.path().to_str().unwrap();
        assert_eq!((head(cwd), dirty(cwd)), (None, vec![]), "not a repo");
        sh(d.path(), &["init", "-q"]);
        write(d.path(), "README.md");
        sh(d.path(), &["add", "."]);
        sh(d.path(), &["commit", "-qm", "one"]);
        let before = head(cwd).unwrap();
        for f in ["backend/src/a.rs", "backend/src/b.rs", "backend/src/acp/c.rs", "app/x.swift"] {
            write(d.path(), f);
        }
        sh(d.path(), &["add", "."]);
        sh(d.path(), &["commit", "-qm", "two"]);
        let after = head(cwd).unwrap();
        write(d.path(), "backend/src/new.rs"); // left untracked
        std::fs::write(d.path().join("README.md"), "edited").unwrap();
        let dirty = dirty(cwd);
        assert_eq!(dirty, ["README.md", "backend/src/new.rs"]);
        let f = files(cwd, &before, &after, &dirty);
        assert_eq!(f.len(), 6);
        let got: Vec<_> = areas(&f).into_iter().collect();
        assert_eq!(got, [(".".to_string(), 1), ("app".into(), 1), ("backend/src".into(), 4)]);
        // no folder above half: top-level folders only
        let flat: Vec<_> = areas(&["a/x/y".into(), "b/z".into()]).into_iter().collect();
        assert_eq!(flat, [("a".to_string(), 1), ("b".into(), 1)]);
    }

    fn turn(id: i64, kind: &str, prompt: &str, shown: Option<&str>, reply: &str) -> TurnRow {
        TurnRow {
            id,
            kind: kind.into(),
            started: format!("2026-12-01T10:0{id}:00.000Z"),
            ended: format!("2026-12-01T10:0{id}:30.000Z"),
            prompt: prompt.into(),
            shown: shown.map(String::from),
            reply: reply.into(),
        }
    }

    fn ids(r: &Route) -> Vec<&str> {
        r.nodes.iter().map(|n| n.id.as_str()).collect()
    }

    fn edges(r: &Route) -> Vec<(&str, &str, &str)> {
        r.edges.iter().map(|e| (e.from.as_str(), e.to.as_str(), e.kind)).collect()
    }

    #[test]
    fn the_route_folds_turns_into_steers_gates_legs_and_evidence() {
        let turns = [
            turn(1, "seed", "briefing", None, "reading"), // a briefing nobody typed: no node
            turn(2, "seed", "briefing", Some("Fix restarts"), "no block here"),
            turn(
                3,
                "user",
                "Looks good",
                None,
                "```changes\nheadline: Restarts work\n- Restart | shipped\n- Pill | found by Claude\nchecked: tests 41 green\n```",
            ),
            turn(4, "user", "  feels right, write them", None, "```changes\nheadline: Blockers\n- Rows | not asked for\n```"),
            turn(5, "user", "Ship it", None, "done"),
        ];
        let fp = HashMap::from([(3, BTreeMap::from([("app".to_string(), 2)]))]);
        let ev = [
            EventRow { id: 9, kind: "comment".into(), text: "note".into(), at: "2026-12-01T10:03:45.000Z".into() },
            EventRow { id: 10, kind: "created".into(), text: "x".into(), at: "2026-12-01T10:03:46.000Z".into() },
        ];
        let r = build(&turns, &fp, &ev);
        assert_eq!(ids(&r), ["s2", "s3", "f3-0", "l3", "c3-0", "e9", "s4", "l4", "s5"]);
        assert_eq!(
            edges(&r),
            [
                ("s2", "s3", "route"),
                ("s3", "f3-0", "route"),
                ("f3-0", "l3", "route"),
                ("l3", "c3-0", "evidence"),
                ("l3", "e9", "route"),
                ("e9", "s4", "route"),
                ("s4", "l4", "unasked"),
                ("l4", "s5", "route"),
            ]
        );
        let kinds: Vec<_> = r.nodes.iter().map(|n| (n.kind, n.ev)).collect();
        assert_eq!(kinds[0], ("steer", None));
        assert_eq!(kinds[2], ("ev", Some("found")));
        assert_eq!((r.nodes[6].kind, r.nodes[8].kind), ("gate", "gate"));
        assert_eq!(r.nodes[0].text.as_deref(), Some("Fix restarts"), "a seed shows its `shown`");
        let leg = &r.nodes[3];
        assert_eq!((leg.turn, leg.headline.as_deref(), leg.areas["app"]), (Some(3), Some("Restarts work"), 2));
        assert_eq!(leg.started.as_deref(), Some("2026-12-01T10:03:00.000Z"));
        assert_eq!(leg.changes.len(), 2);
        assert!(r.nodes.iter().all(|n| !n.at.is_empty()));
        assert_eq!(build(&[], &HashMap::new(), &[]), Route::default());
    }

    #[test]
    fn nodes_carry_the_phase_they_happened_in_and_legs_their_so_far_line() {
        let turns = [
            turn(1, "user", "go", None, "```changes\nheadline: A\nso far: Probing restarts\n```"),
            turn(2, "user", "Feels right", None, "```changes\nheadline: B\n```"),
        ];
        let ph = |id, at: &str, text: &str| EventRow { id, kind: "phase".into(), text: text.into(), at: at.into() };
        let ev = [ph(1, "2026-12-01T10:01:45.000Z", "proto → spec"), ph(2, "2026-12-01T10:05:00.000Z", "spec → build")];
        let r = build(&turns, &HashMap::new(), &ev);
        let phases: Vec<_> = r.nodes.iter().map(|n| (n.id.as_str(), n.phase.as_deref())).collect();
        assert_eq!(phases, [("s1", Some("proto")), ("l1", Some("proto")), ("s2", Some("spec")), ("l2", Some("spec"))]);
        assert_eq!(r.nodes[1].so_far.as_deref(), Some("Probing restarts"));
        assert!(build(&turns, &HashMap::new(), &[]).nodes.iter().all(|n| n.phase.is_none()));
    }

    #[test]
    fn a_stored_session_gives_its_route_and_an_unknown_one_none() {
        let (_d, c) = crate::db::temp_db();
        c.execute(
            "INSERT INTO acp_turns(key,kind,started,ended,prompt,reply) VALUES('A-1','user','2026-12-01T10:00:00.000Z','2026-12-01T10:01:00.000Z','go','```changes\nheadline: H\n```')",
            [],
        )
        .unwrap();
        let r = for_key(&c, "A-1").unwrap();
        assert_eq!(ids(&r), ["s1", "l1"]);
        assert_eq!(for_key(&c, "NOPE-1").unwrap(), Route::default());
    }
}
