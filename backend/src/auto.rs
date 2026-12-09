//! Automatic ladder runs: the daemon drives Claude through a ticket's units, one failing test at a time.
//! One run per ticket, its Claude session keyed `auto:<ticket>` in the ticket's repo. The loop waits on the hub's
//! turn-end signal (`Hub::wait_turn`), answers the permissions its policy allows and leaves the rest pending for
//! the app. Units, steps and diffs are written to the `units` table as they happen, so the app only reads them.
use crate::acp::{lock, Hub, StartArgs, AUTO_PREFIX};
use crate::ctx::Ctx;
use crate::tools::str_arg;
use crate::util::{iso_from_ms, Conflict};
use crate::{tickets, units, workbench};
use anyhow::{anyhow, bail, Result};
use serde_json::{json, Value};
use std::path::{Component, Path, PathBuf};
use std::process::Command;
use std::sync::{Arc, Mutex};
use std::time::Instant;

const MAX_TRIES: i64 = 3;

/// What a unit-test run says.
pub struct UnitRun {
    pub ok: bool,
    pub secs: f64,
    pub output: String,
    pub first_error: Option<String>,
}

/// Runs a unit's test in the ticket's repo (blocking). Injectable so tests need no cargo.
pub type Runner = Arc<dyn Fn(&Ctx, &str, &str) -> Result<UnitRun> + Send + Sync>;

pub fn cargo_runner() -> Runner {
    Arc::new(|ctx, ticket, test| {
        let r = workbench::run(&ctx.db()?, &json!({"ticket": ticket, "kind": "unit", "test": test}))?;
        Ok(UnitRun {
            ok: r["ok"].as_bool().unwrap_or(false),
            secs: r["secs"].as_f64().unwrap_or(0.0),
            output: r["output"].as_str().unwrap_or_default().into(),
            first_error: r["first_error"].as_str().map(String::from),
        })
    })
}

#[derive(Clone)]
struct RunState {
    running: bool,
    unit: Option<i64>,
    idx: Option<i64>,
    tries: i64,
    phase: String,
}

pub struct Run {
    ticket: String,
    autoplay: bool,
    state: Mutex<RunState>,
    task: Mutex<Option<tokio::task::JoinHandle<()>>>,
}

impl Run {
    fn set(&self, f: impl FnOnce(&mut RunState)) {
        f(&mut lock(&self.state));
    }

    fn phase(&self, p: impl Into<String>) {
        self.set(|s| s.phase = p.into());
    }

    fn status(&self) -> Value {
        let s = lock(&self.state).clone();
        json!({
            "ticket": self.ticket, "session": format!("{AUTO_PREFIX}{}", self.ticket), "running": s.running,
            "autoplay": self.autoplay, "unit": s.unit, "idx": s.idx, "try": s.tries, "phase": s.phase,
        })
    }
}

fn idle(ticket: &str) -> Value {
    json!({"ticket": ticket, "session": format!("{AUTO_PREFIX}{ticket}"), "running": false, "autoplay": null,
           "unit": null, "idx": null, "try": 0, "phase": "idle"})
}

/// The next unit with a red check (a test name) that is not green yet.
fn next_unit(ctx: &Ctx, ticket: &str) -> Result<Option<Value>> {
    Ok(units::list(&ctx.db()?, ticket)?
        .into_iter()
        .find(|u| u["status"] != "green" && u["test_name"].as_str().is_some_and(|t| !t.is_empty())))
}

/// `auto.start`: begins a run in the background and returns its status. Needs the daemon.
pub fn start(ctx: &Ctx, ticket: &str, autoplay: bool, runner: Runner) -> Result<Value> {
    let hub = ctx.hub()?;
    tickets::get(&ctx.db()?, ticket)?;
    if let Some(r) = lock(&hub.auto).get(ticket).filter(|r| lock(&r.state).running) {
        bail!(Conflict(format!("{ticket} already has an automatic run: {}", lock(&r.state).phase)));
    }
    if next_unit(ctx, ticket)?.is_none() {
        bail!("{ticket} has no unit with a red check (a test_name) left to make green");
    }
    let run = Arc::new(Run {
        ticket: ticket.into(),
        autoplay,
        state: Mutex::new(RunState { running: true, unit: None, idx: None, tries: 0, phase: "starting".into() }),
        task: Mutex::new(None),
    });
    lock(&hub.auto).insert(ticket.into(), run.clone());
    let handle =
        tokio::runtime::Handle::try_current().map_err(|_| anyhow!("automatic runs live in the ADHDev daemon"))?;
    let task = handle.spawn({
        let (ctx, run) = (ctx.clone(), run.clone());
        async move {
            let end = unit_by_unit(&ctx, &hub, &run, &runner).await.unwrap_or_else(|e| format!("run failed: {e:#}"));
            run.set(|s| {
                s.running = false;
                s.phase = end;
            });
        }
    });
    *lock(&run.task) = Some(task);
    Ok(run.status())
}

/// `auto.stop`: ends the run and interrupts Claude's turn. The unit keeps what it has recorded so far.
pub fn stop(ctx: &Ctx, ticket: &str) -> Result<Value> {
    let hub = ctx.hub()?;
    let Some(run) = lock(&hub.auto).get(ticket).cloned() else { return Ok(idle(ticket)) };
    if lock(&run.state).running {
        if let Some(t) = lock(&run.task).take() {
            t.abort();
        }
        run.set(|s| {
            s.running = false;
            s.phase = "stopped by you".into();
        });
        let _ = crate::acp::block_on(hub.cancel(&format!("{AUTO_PREFIX}{ticket}")))?;
        // none running is fine
    }
    Ok(run.status())
}

pub fn status(ctx: &Ctx, ticket: &str) -> Result<Value> {
    Ok(lock(&ctx.hub()?.auto).get(ticket).map_or_else(|| idle(ticket), |r| r.status()))
}

async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> Result<T> {
    tokio::task::spawn_blocking(f).await.map_err(|e| anyhow!("{e}"))
}

async fn run_unit(ctx: &Ctx, runner: &Runner, ticket: &str, test: &str) -> Result<UnitRun> {
    let (ctx, runner, ticket, test) = (ctx.clone(), runner.clone(), ticket.to_string(), test.to_string());
    blocking(move || runner(&ctx, &ticket, &test)).await?
}

fn upd(ctx: &Ctx, v: Value) -> Result<Value> {
    units::update(&ctx.db()?, &v)
}

/// Works the ladder until it is done, stops or fails. Returns the final phase text.
async fn unit_by_unit(ctx: &Ctx, hub: &Arc<Hub>, run: &Run, runner: &Runner) -> Result<String> {
    let ticket = run.ticket.as_str();
    let key = format!("{AUTO_PREFIX}{ticket}");
    let root = workbench::repo_root(&ctx.db()?, ticket)?;
    let mut roots = vec![root.clone()];
    roots.extend(root.canonicalize());
    let policy = move |call: &Value| allowed(call, &roots);
    loop {
        let Some(u) = next_unit(ctx, ticket)? else { return Ok("ladder done: no more units with a red test".into()) };
        let (id, idx) = (u["id"].as_i64().unwrap_or(0), u["idx"].as_i64().unwrap_or(0));
        let test = u["test_name"].as_str().unwrap_or_default().to_string();
        let t0 = Instant::now();
        run.set(|s| {
            (s.unit, s.idx, s.tries, s.phase) = (Some(id), Some(idx), 0, format!("unit {idx}: running its red test"))
        });
        insert_test_if_missing(&root, &u)?;
        let before = snapshot(&root);
        let first = run_unit(ctx, runner, ticket, &test).await?;
        let now = iso_from_ms(ctx.now());
        let reset = json!({"id": id, "tries": 0, "steps": [], "change": null, "diff": null, "secs": null,
                           "green_msg": null, "greened": null, "started": now});
        upd(ctx, reset)?;
        let mut output = first.output.clone();
        let mut ok = first.ok;
        if ok {
            upd(ctx, json!({"id": id, "red_msg": "already green"}))?;
        } else {
            upd(ctx, json!({"id": id, "status": "red", "red_msg": red_msg(&first)}))?;
        }
        let (mut steps, mut change): (Vec<Value>, Option<String>) = (vec![], None);
        let mut tries = 0;
        while !ok && tries < MAX_TRIES {
            tries += 1;
            run.set(|s| (s.tries, s.phase) = (tries, format!("unit {idx} · try {tries} · Claude working")));
            upd(ctx, json!({"id": id, "tries": tries}))?;
            let text = if tries == 1 { brief(&u, &output) } else { still_red(&output) };
            let since = hub.last_turn(&key)?;
            hub.start(&key, StartArgs { prompt: Some(text), ..Default::default() }).await?;
            let turn = hub.wait_turn(&key, since, &policy).await?;
            if let Some(e) = turn["error"].as_str() {
                bail!("Claude's turn failed: {e}");
            }
            let (s, c) = parse_reply(turn["reply"].as_str().unwrap_or_default(), &turn["tools"]);
            steps.extend(s);
            change = c.or(change);
            run.phase(format!("unit {idx} · try {tries} · running the unit test"));
            let r = run_unit(ctx, runner, ticket, &test).await?;
            ok = r.ok;
            steps.push(
                json!({"kind": "run · unit", "what": if ok { "green".into() } else { format!("red: {}", red_msg(&r)) },
                              "why": format!("the gate: `cargo test {test}`")}),
            );
            output = r.output;
            upd(ctx, json!({"id": id, "steps": steps, "change": change}))?;
        }
        if !ok {
            upd(ctx, json!({"id": id, "status": "stopped"}))?;
            return Ok(format!("unit {idx} still red after {MAX_TRIES} tries · stopped"));
        }
        let diff = before.zip(snapshot(&root)).and_then(|(a, b)| git_diff(&root, &a, &b)).filter(|d| !d.is_empty());
        upd(
            ctx,
            json!({"id": id, "status": "green", "green_msg": format!("{test} passes"), "diff": diff,
                        "secs": t0.elapsed().as_secs_f64(), "greened": iso_from_ms(ctx.now())}),
        )?;
        if next_unit(ctx, ticket)?.is_none() {
            return Ok("ladder done: no more units with a red test".into());
        }
        if !run.autoplay {
            return Ok(format!("unit {idx} green · Auto-play is off: read Route, then press Run for the next unit"));
        }
    }
}

fn red_msg(r: &UnitRun) -> String {
    r.first_error
        .clone()
        .or_else(|| r.output.lines().rev().find(|l| !l.trim().is_empty()).map(String::from))
        .unwrap_or_default()
}

fn brief(u: &Value, output: &str) -> String {
    let test = u["test_name"].as_str().unwrap_or_default();
    let file = u["files"][0].as_str().map(|f| format!(" in {f}")).unwrap_or_default();
    format!(
        "You are working a learning ladder automatically, one unit at a time, TDD-style. The crate is the current directory.\n\
         Unit {}: {}. {}\n\
         The gate is the red test `{test}`{file}. Run `cargo test {test}` to check; `cargo check --tests` for compile errors.\n\
         Rules: make only this test green, with the smallest change. Never edit or delete tests. Write the code above the `mod tests` block.\n\
         When you are done, end your reply with exactly these two blocks:\n\
         ROUTE\n\
         - <what you did or checked> — <why>\n\
         (3 to 6 lines, in order)\n\
         CHANGE\n\
         <the change as 2 to 6 lines of plain pseudocode, no Rust syntax>\n\n\
         The unit test currently says:\n{output}",
        u["idx"], u["title"].as_str().unwrap_or_default(), u["card"].as_str().unwrap_or_default(),
    )
}

fn still_red(output: &str) -> String {
    format!("Still red. The unit test says:\n{output}\nFix it, then end with the same ROUTE and CHANGE blocks.")
}

/// Puts the unit's `test_code` before the closing brace of its first file (the test module), unless the test is
/// already there.
fn insert_test_if_missing(root: &Path, u: &Value) -> Result<()> {
    let (Some(code), Some(file), Some(test)) =
        (u["test_code"].as_str().filter(|c| !c.is_empty()), u["files"][0].as_str(), u["test_name"].as_str())
    else {
        return Ok(());
    };
    let path = root.join(file);
    let src = std::fs::read_to_string(&path)?;
    if src.contains(&format!("fn {test}(")) {
        return Ok(());
    }
    let close = src.rfind('}').ok_or_else(|| anyhow!("{file} has no closing brace to put the test before"))?;
    std::fs::write(&path, format!("{}{code}\n{}", &src[..close], &src[close..]))?;
    Ok(())
}

/// The steps and the change of one turn. `ROUTE` lines are `- what — why`; without any, the turn's tool calls
/// stand in as steps (`tools` is the turn's stored tool array).
pub fn parse_reply(reply: &str, tools: &Value) -> (Vec<Value>, Option<String>) {
    let lines: Vec<&str> = reply.lines().collect();
    let at = |name: &str| lines.iter().rposition(|l| l.trim() == name);
    let mut steps = vec![];
    if let Some(r) = at("ROUTE") {
        for l in &lines[r + 1..] {
            let t = l.trim();
            if t == "CHANGE" {
                break;
            }
            let Some(body) = t.strip_prefix("- ") else { continue };
            let (what, why) = body.split_once(" — ").unwrap_or((body, ""));
            steps.push(json!({"kind": kind_of(what), "what": what.trim(), "why": why.trim()}));
        }
    }
    if steps.is_empty() {
        steps = tools
            .as_array()
            .into_iter()
            .flatten()
            .map(|t| json!({"kind": t["kind"].as_str().unwrap_or("tool"), "what": t["title"].as_str().unwrap_or("tool call"), "why": ""}))
            .collect();
    }
    let change = at("CHANGE")
        .map(|c| {
            lines[c + 1..].iter().filter(|l| !l.trim_start().starts_with("```")).copied().collect::<Vec<_>>().join("\n")
        })
        .map(|c| c.trim().to_string())
        .filter(|c| !c.is_empty());
    (steps, change)
}

/// A step's kind from its first verb.
fn kind_of(what: &str) -> &'static str {
    let verb = what.split_whitespace().next().unwrap_or_default().to_lowercase();
    if verb.starts_with("ran") || verb.starts_with("run") {
        return if what.to_lowercase().contains("check") { "check" } else { "run · unit" };
    }
    if ["read", "checked", "looked", "inspected", "opened", "listed", "confirmed", "found"].contains(&verb.as_str()) {
        return "read";
    }
    "edit"
}

/// The permission policy of automatic runs: file edits inside the repo and shell commands that stay inside it.
/// Everything else stays pending for the app. ponytail: a heuristic over the command's words, not a sandbox.
pub fn allowed(call: &Value, roots: &[PathBuf]) -> bool {
    let inside = |p: &str| {
        let p = Path::new(p);
        !p.components().any(|c| c == Component::ParentDir)
            && (!p.is_absolute() || roots.iter().any(|r| p.starts_with(r)))
    };
    let raw = &call["rawInput"];
    match call["kind"].as_str() {
        Some("edit") => {
            let paths: Vec<&str> = call["locations"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|l| l["path"].as_str())
                .chain(["file_path", "path"].iter().filter_map(|k| raw[k].as_str()))
                .collect();
            !paths.is_empty() && paths.iter().all(|p| inside(p))
        }
        Some("execute") => raw["command"].as_str().is_some_and(|cmd| {
            !cmd.trim().is_empty()
                && cmd.split_whitespace().all(|w| {
                    let w = w.trim_start_matches(['>', '<', '"', '\'', '(', '=']);
                    !w.starts_with('~')
                        && (w == "/dev/null" || !w.starts_with('/') || inside(w))
                        && !w.split('/').any(|c| c == "..")
                })
        }),
        _ => false,
    }
}

fn git(root: &Path, args: &[&str], index: Option<&Path>) -> Option<String> {
    let mut c = Command::new("git");
    c.args(args).current_dir(root);
    if let Some(i) = index {
        c.env("GIT_INDEX_FILE", i);
    }
    let out = c.output().ok().filter(|o| o.status.success())?;
    String::from_utf8(out.stdout).ok()
}

/// The repo's working tree as a git tree object, built in a scratch index so the user's index is untouched.
/// `None` outside a git repo.
fn snapshot(root: &Path) -> Option<String> {
    let dir = git(root, &["rev-parse", "--absolute-git-dir"], None)?;
    let index = Path::new(dir.trim()).join("adhd-auto-index");
    let _ = std::fs::remove_file(&index);
    let tree = git(root, &["add", "-A"], Some(&index)).and_then(|_| git(root, &["write-tree"], Some(&index)));
    let _ = std::fs::remove_file(&index);
    tree.map(|t| t.trim().to_string())
}

fn git_diff(root: &Path, a: &str, b: &str) -> Option<String> {
    git(root, &["diff", "-U2", a, b], None)
}

pub fn start_tool(ctx: &Ctx, a: &Value) -> Result<Value> {
    let autoplay = match a.get("autoplay") {
        None | Some(Value::Null) => true,
        Some(v) => v.as_bool().ok_or_else(|| anyhow!("autoplay must be true or false"))?,
    };
    start(ctx, &str_arg(a, "ticket")?, autoplay, cargo_runner())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::acp::fake::{chunk, Fake};
    use crate::db::tempdir::Dir;
    use crate::tmux::Tmux;
    use std::time::Duration;

    struct H {
        _d: Dir,
        ctx: Ctx,
        fake: Fake,
        hub: Arc<Hub>,
        ticket: String,
        repo: PathBuf,
    }

    fn harness(tests: &[&str]) -> H {
        let d = Dir::new();
        let repo = d.path().join("fx");
        std::fs::create_dir_all(repo.join("src")).unwrap();
        std::fs::write(repo.join("src/lib.rs"), "pub fn two() -> i32 { 1 }\n").unwrap();
        let git =
            |a: &[&str]| assert!(Command::new("git").args(a).current_dir(&repo).output().unwrap().status.success());
        git(&["init", "-q"]);
        git(&["add", "-A"]);
        git(&["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "init"]);
        let ctx = Ctx::for_test(d.path(), Tmux::private("auto-unit"));
        let fake = Fake::default();
        let hub = Hub::new(ctx.clone(), fake.spawn());
        let conn = ctx.db().unwrap();
        conn.execute("INSERT INTO repos(name,path) VALUES('fx', ?)", [repo.to_string_lossy()]).unwrap();
        let ticket = tickets::create(
            &conn,
            tickets::NewTicket { repo: "fx".into(), title: "Ladder".into(), ..Default::default() },
        )
        .unwrap();
        for t in tests {
            units::add(
                &conn,
                &json!({"ticket": ticket, "title": format!("unit {t}"), "test_name": t, "card": "learn it"}),
            )
            .unwrap();
        }
        H { _d: d, ctx, fake, hub, ticket, repo }
    }

    fn red(msg: &str) -> UnitRun {
        UnitRun { ok: false, secs: 0.1, output: format!("panicked: {msg}"), first_error: Some(msg.into()) }
    }

    fn green() -> UnitRun {
        UnitRun { ok: true, secs: 0.1, output: "ok".into(), first_error: None }
    }

    /// A runner that answers per test from a script: the n-th call of a test gets `script(test, n)`.
    fn scripted(f: impl Fn(&str, usize) -> UnitRun + Send + Sync + 'static) -> Runner {
        let counts = Mutex::new(std::collections::HashMap::<String, usize>::new());
        Arc::new(move |_, _, test| {
            let n = {
                let mut c = counts.lock().unwrap();
                let n = c.entry(test.into()).or_insert(0);
                *n += 1;
                *n
            };
            Ok(f(test, n))
        })
    }

    async fn until(what: &str, f: impl Fn() -> bool) {
        for _ in 0..500 {
            if f() {
                return;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        panic!("timed out waiting for {what}");
    }

    fn run_of(h: &H) -> Arc<Run> {
        lock(&h.hub.auto).get(&h.ticket).cloned().expect("a run")
    }

    async fn finished(h: &H) -> Value {
        until("the run to end", || !lock(&run_of(h).state).running).await;
        run_of(h).status()
    }

    fn unit(h: &H, i: usize) -> Value {
        units::list(&h.ctx.db().unwrap(), &h.ticket).unwrap().remove(i)
    }

    const REPLY: &str = "Done.\nROUTE\n- read lib.rs — find the function\n- changed two() — make it return 2\nCHANGE\nreturn the number two";

    #[tokio::test]
    async fn red_then_green_on_the_second_try() {
        let h = harness(&["two_is_two"]);
        h.fake.configure(|c| c.updates = vec![chunk(REPLY)]);
        let repo = h.repo.clone();
        // red before Claude, red after its first try, green after the second (which "edits" the file)
        let runner = scripted(move |_, n| match n {
            1 => red("left: 1 right: 2"),
            2 => red("still 1"),
            _ => {
                std::fs::write(repo.join("src/lib.rs"), "pub fn two() -> i32 { 2 }\n").unwrap();
                green()
            }
        });
        let st = start(&h.ctx, &h.ticket, true, runner).unwrap();
        assert_eq!(
            (st["running"].as_bool(), st["session"].as_str()),
            (Some(true), Some(format!("auto:{}", h.ticket).as_str()))
        );
        let st = finished(&h).await;
        assert_eq!(st["phase"], "ladder done: no more units with a red test", "{st}");
        let u = unit(&h, 0);
        assert_eq!((u["status"].as_str(), u["tries"].as_i64()), (Some("green"), Some(2)), "{u}");
        assert_eq!(u["red_msg"], "left: 1 right: 2");
        assert_eq!(u["green_msg"], "two_is_two passes");
        assert_eq!(u["change"], "return the number two");
        assert!(u["diff"].as_str().unwrap().contains("+pub fn two() -> i32 { 2 }"), "{u}");
        assert!(u["secs"].as_f64().is_some() && u["started"].is_string() && u["greened"].is_string());
        let steps = u["steps"].as_array().unwrap();
        assert_eq!(steps.len(), 6, "2 ROUTE lines + a run per try, twice: {steps:?}");
        assert_eq!(
            (steps[0]["kind"].as_str(), steps[1]["kind"].as_str(), steps[2]["kind"].as_str()),
            (Some("read"), Some("edit"), Some("run · unit"))
        );
        assert_eq!(steps[1]["why"], "make it return 2");
        let prompts = h.fake.params("session/prompt");
        assert_eq!(prompts.len(), 2);
        let text = |i: usize| prompts[i]["prompt"][0]["text"].as_str().unwrap().to_string();
        assert!(text(0).contains("Unit 1: unit two_is_two. learn it") && text(0).contains("left: 1 right: 2"));
        assert!(text(1).starts_with("Still red.") && text(1).contains("still 1"));
    }

    #[tokio::test]
    async fn three_tries_red_stops_the_run() {
        let h = harness(&["a", "b"]);
        let runner = scripted(|_, _| red("nope"));
        start(&h.ctx, &h.ticket, true, runner).unwrap();
        let st = finished(&h).await;
        assert!(st["phase"].as_str().unwrap().contains("still red after 3 tries"), "{st}");
        assert_eq!(st["try"], 3);
        let (a, b) = (unit(&h, 0), unit(&h, 1));
        assert_eq!(
            (a["status"].as_str(), a["tries"].as_i64(), b["status"].as_str()),
            (Some("stopped"), Some(3), Some("todo"))
        );
        assert_eq!(h.fake.params("session/prompt").len(), 3);
        // the tool calls stand in for steps when there is no ROUTE: none here, so only the runs show
        assert_eq!(a["steps"].as_array().unwrap().len(), 3);
    }

    #[tokio::test]
    async fn auto_play_off_stops_after_one_green_and_on_goes_on() {
        let h = harness(&["a", "b"]);
        let runner = scripted(|_, n| if n == 1 { red("x") } else { green() });
        start(&h.ctx, &h.ticket, false, runner.clone()).unwrap();
        let st = finished(&h).await;
        assert!(st["phase"].as_str().unwrap().contains("Auto-play is off"), "{st}");
        assert_eq!((unit(&h, 0)["status"].as_str(), unit(&h, 1)["status"].as_str()), (Some("green"), Some("todo")));
        // Run again: it picks up at the next unit, and with Auto-play on finishes the ladder
        start(&h.ctx, &h.ticket, true, runner).unwrap();
        let st = finished(&h).await;
        assert_eq!(st["phase"], "ladder done: no more units with a red test");
        assert_eq!(unit(&h, 1)["status"], "green");
    }

    #[tokio::test]
    async fn one_run_per_ticket_and_nothing_to_run_is_an_error() {
        let h = harness(&["a"]);
        h.fake.configure(|c| c.hold = true);
        start(&h.ctx, &h.ticket, true, scripted(|_, _| red("x"))).unwrap();
        let e = start(&h.ctx, &h.ticket, true, scripted(|_, _| red("x"))).unwrap_err();
        assert!(e.downcast_ref::<Conflict>().is_some(), "{e:#}");
        until("Claude to work", || h.fake.params("session/prompt").len() == 1).await;
        assert_eq!(status(&h.ctx, &h.ticket).unwrap()["running"], true);
        let ctx = h.ctx.clone();
        let t = h.ticket.clone();
        let st = blocking(move || stop(&ctx, &t)).await.unwrap().unwrap();
        assert_eq!((st["running"].as_bool(), st["phase"].as_str()), (Some(false), Some("stopped by you")));
        let none = harness(&[]);
        assert!(start(&none.ctx, &none.ticket, true, scripted(|_, _| green())).is_err());
        assert_eq!(status(&none.ctx, &none.ticket).unwrap()["phase"], "idle");
    }

    #[tokio::test]
    async fn permissions_inside_the_repo_are_answered_and_others_stay_pending() {
        let h = harness(&["a"]);
        let cmd = format!("cd {} && cargo test a", h.repo.display());
        h.fake.configure(|c| {
            c.permission = true;
            c.tool_call = Some(json!({"title": "Run", "kind": "execute", "rawInput": {"command": cmd}}));
        });
        let runner = scripted(|_, n| if n == 1 { red("x") } else { green() });
        start(&h.ctx, &h.ticket, true, runner.clone()).unwrap();
        let st = finished(&h).await;
        assert_eq!(st["phase"], "ladder done: no more units with a red test", "{st}");
        assert_eq!(
            h.hub.view(&format!("auto:{}", h.ticket)).unwrap()["log"]
                .as_array()
                .unwrap()
                .iter()
                .filter(|l| l["role"] == "answer")
                .count(),
            1
        );

        // an edit of a file outside the repo is not the daemon's to answer
        let h = harness(&["a"]);
        h.fake.configure(|c| {
            c.permission = true;
            c.tool_call = Some(json!({"title": "Edit", "kind": "edit", "locations": [{"path": "/etc/hosts"}]}));
        });
        start(&h.ctx, &h.ticket, true, scripted(|_, n| if n == 1 { red("x") } else { green() })).unwrap();
        let key = format!("auto:{}", h.ticket);
        until("the permission", || h.hub.view(&key).unwrap()["state"] == "needs").await;
        tokio::time::sleep(Duration::from_millis(150)).await;
        let v = h.hub.view(&key).unwrap();
        assert_eq!((v["state"].as_str(), v["permission"]["kind"].as_str()), (Some("needs"), Some("edit")), "{v}");
        assert_eq!(status(&h.ctx, &h.ticket).unwrap()["running"], true);
        // the app answers; the run goes on
        h.hub.permission(&key, "allow").await.unwrap();
        let st = finished(&h).await;
        assert_eq!(st["phase"], "ladder done: no more units with a red test", "{st}");
    }

    #[test]
    fn the_policy_allows_edits_and_commands_inside_the_repo_only() {
        let roots = vec![PathBuf::from("/work/fx")];
        let ok = |c: Value| allowed(&c, &roots);
        assert!(ok(json!({"kind": "edit", "locations": [{"path": "/work/fx/src/lib.rs"}]})));
        assert!(ok(json!({"kind": "edit", "rawInput": {"file_path": "src/lib.rs"}})));
        assert!(!ok(json!({"kind": "edit", "locations": [{"path": "/work/other/x.rs"}]})));
        assert!(!ok(json!({"kind": "edit", "locations": [{"path": "/work/fx/../x.rs"}]})));
        assert!(!ok(json!({"kind": "edit"})), "no path, no answer");
        assert!(ok(json!({"kind": "execute", "rawInput": {"command": "cargo test two 2>&1 >/dev/null"}})));
        assert!(ok(json!({"kind": "execute", "rawInput": {"command": "cd /work/fx && cargo check"}})));
        assert!(!ok(json!({"kind": "execute", "rawInput": {"command": "cat /etc/passwd"}})));
        assert!(!ok(json!({"kind": "execute", "rawInput": {"command": "rm ../x"}})));
        assert!(!ok(json!({"kind": "execute", "rawInput": {"command": "ls ~"}})));
        assert!(!ok(json!({"kind": "execute"})));
        assert!(!ok(json!({"kind": "fetch", "rawInput": {"url": "http://x"}})));
        assert!(
            !ok(json!({"kind": "read", "locations": [{"path": "/work/fx/a"}]})),
            "reads are the agent's own business"
        );
    }

    #[test]
    fn route_and_change_parse_with_and_without_the_blocks() {
        let (s, c) = parse_reply(REPLY, &json!([]));
        assert_eq!(s.len(), 2);
        assert_eq!((s[0]["what"].as_str(), s[0]["why"].as_str()), (Some("read lib.rs"), Some("find the function")));
        assert_eq!(c.as_deref(), Some("return the number two"));
        // a fenced CHANGE, several lines, and a step with no reason
        let (s, c) = parse_reply(
            "ROUTE\n- ran cargo check — compiles\n- tidied\nCHANGE\n```\nadd 1\nreturn it\n```\n",
            &json!([]),
        );
        assert_eq!((s[0]["kind"].as_str(), s[1]["why"].as_str()), (Some("check"), Some("")));
        assert_eq!(c.as_deref(), Some("add 1\nreturn it"));
        // no ROUTE: the turn's tool calls are the steps; no CHANGE: none
        let tools =
            json!([{"title": "Read lib.rs", "kind": "read"}, {"title": "Edit lib.rs", "kind": "edit"}, {"title": "x"}]);
        let (s, c) = parse_reply("All done, it passes now.", &tools);
        assert_eq!(
            s.iter().map(|x| (x["kind"].as_str().unwrap(), x["what"].as_str().unwrap())).collect::<Vec<_>>(),
            [("read", "Read lib.rs"), ("edit", "Edit lib.rs"), ("tool", "x")]
        );
        assert_eq!(c, None);
        assert_eq!(parse_reply("", &json!([])), (vec![], None));
    }

    #[test]
    fn a_test_is_inserted_once_before_the_closing_brace() {
        let d = Dir::new();
        std::fs::write(d.path().join("t.rs"), "mod tests {\n    fn old() {}\n}\n").unwrap();
        let u = json!({"test_code": "    fn new_one() {}", "files": ["t.rs"], "test_name": "new_one"});
        insert_test_if_missing(d.path(), &u).unwrap();
        insert_test_if_missing(d.path(), &u).unwrap();
        assert_eq!(
            std::fs::read_to_string(d.path().join("t.rs")).unwrap(),
            "mod tests {\n    fn old() {}\n    fn new_one() {}\n}\n"
        );
    }
}
