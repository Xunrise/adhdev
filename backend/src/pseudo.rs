//! Pseudocode view of a file, one item at a time: the app cuts the file into its functions and types (tree-sitter) and
//! asks Claude (`claude -p`, haiku, no tools) for each one's head, outline and steps, then once for the file's sections.
//! Every answer is cached by a hash of the prompt version, the model, the question and its input, so an unchanged
//! function is never asked twice. All `claude -p` calls of the daemon share one limiter (see `run_claude`).
use crate::util::now_iso;
use crate::panes;
use anyhow::{anyhow, bail, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::hash::{Hash, Hasher};
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Condvar, Mutex};
use std::time::{Duration, Instant};

/// Bump when a prompt or schema changes, so old cache entries stop matching.
const PROMPT_VERSION: &str = "3";
const MODEL: &str = "haiku";
const TIMEOUT: Duration = Duration::from_secs(120);
/// At most this many `claude -p` processes at once, whoever asks (pseudocode, lanes, pieces); the rest wait their turn.
pub(crate) const CLAUDE_PARALLEL: usize = 4;

const ITEM_PROMPT: &str = r#"You turn one item of a source file (a function, a method or a type) into pseudocode for a reader who wants to understand what it does without reading the code. The item is on stdin with line numbers (`N| `), 1 being its first line.

Return:
- `head`: the declaration cut down to name and parameter names, in the file's own syntax but without types: `fn load(conn, key)`, `struct Context`, `const LIMIT`.
- `outline`: one plain sentence, at most 90 characters, saying what it does and what comes out of it.
- `steps`: for a function, its body cut into steps that cover every statement exactly once, in order, as runs of consecutive lines (1-based inclusive `start` and `end` from the numbers shown, never overlapping). A step is one action or decision a domain expert would name; aim for 2 to 8 code lines per step and always fewer steps than statements. Each step is ONE line of pseudocode, at most 90 characters, lowercase start, terse: arrows (→) for results, `;` between actions, `|` between alternatives. Put a decision with its outcomes on one line when they fit ("no ticket → error NotFound"); otherwise give the decision its own step and each outcome a step with `depth` 1. Everything else is depth 0. Plumbing (null checks, logging, aliases, unwrapping, returning what was just built) never gets a step of its own: fold it into a neighbour. Keep domain words verbatim (names of types, statuses, errors, tables); drop language words. Types and constants have no steps: return an empty list."#;
const ITEM_SCHEMA: &str = r##"{"type":"object","properties":{"head":{"type":"string"},"outline":{"type":"string"},"steps":{"type":"array","items":{"type":"object","properties":{"start":{"type":"integer"},"end":{"type":"integer"},"text":{"type":"string"},"depth":{"type":"integer"}},"required":["start","end","text","depth"]}}},"required":["head","outline","steps"]}"##;

const SECTIONS_PROMPT: &str = r#"You group the items of a source file into sections for a reader. stdin lists them in order, one per line, as `N| declaration`, N being the item's first line; an indented entry is a member of the entry above it.

Return `summary`: one sentence, at most 15 words, saying what the file is for. Return `sections`: the file's parts in order (a type with its impl, a group of related functions, the tests, a config block), each with `start`, the N of its first entry, and `title`, a short heading of 2 to 6 words in plain language, like a chapter title. Every entry belongs to exactly one section."#;
const SECTIONS_SCHEMA: &str = r##"{"type":"object","properties":{"summary":{"type":"string"},"sections":{"type":"array","items":{"type":"object","properties":{"start":{"type":"integer"},"title":{"type":"string"}},"required":["start","title"]}}},"required":["summary","sections"]}"##;

/// The file to read: `path` as given when absolute, else relative to the repo of `ticket` (never outside it).
fn resolve(conn: &Connection, a: &Value) -> Result<PathBuf> {
    let path = crate::tools::str_arg(a, "path")?;
    let p = Path::new(&path);
    if p.is_absolute() {
        return Ok(p.to_path_buf());
    }
    let ticket = crate::tools::opt_str(a, "ticket")
        .ok_or_else(|| anyhow!("path must be absolute, or give a ticket to resolve it in"))?;
    if p.components().any(|c| matches!(c, Component::ParentDir)) {
        bail!("path must stay inside the repo");
    }
    Ok(crate::workbench::repo_root(conn, &ticket)?.join(p))
}

/// One item's pseudocode. Args: `path` (the file, for Claude's working directory), `ticket`, `code` (the item's text).
/// Returns {head, outline, steps: [{start, end, text, depth}], secs, cached}, lines counted in `code`.
pub fn summarise(conn: &Connection, a: &Value) -> Result<Value> {
    let code = crate::tools::str_arg(a, "code")?;
    item_with(conn, &panes::claude_bin()?, &resolve(conn, a)?, &code, TIMEOUT)
}

/// The file's sections. Args: `path`, `ticket`, `items` (one `N| declaration` per line). Returns {summary, sections:
/// [{start, title}], secs, cached}.
pub fn sections(conn: &Connection, a: &Value) -> Result<Value> {
    let items = crate::tools::str_arg(a, "items")?;
    sections_with(conn, &panes::claude_bin()?, &resolve(conn, a)?, &items, TIMEOUT)
}

fn numbered(text: &str) -> String {
    text.lines().enumerate().map(|(i, l)| format!("{}| {l}\n", i + 1)).collect()
}

/// `bin` and `timeout` are parameters so tests need neither the environment nor two minutes.
fn item_with(conn: &Connection, bin: &str, file: &Path, code: &str, timeout: Duration) -> Result<Value> {
    let lines = code.lines().count() as i64;
    ask(conn, bin, file, ITEM_PROMPT, ITEM_SCHEMA, &numbered(code), timeout, |v| {
        if !(v["head"].is_string() && v["outline"].is_string()) {
            bail!("claude returned no head and outline");
        }
        Ok(json!({"head": v["head"], "outline": v["outline"], "steps": steps_within(&v["steps"], lines)}))
    })
}

fn sections_with(conn: &Connection, bin: &str, file: &Path, items: &str, timeout: Duration) -> Result<Value> {
    ask(conn, bin, file, SECTIONS_PROMPT, SECTIONS_SCHEMA, items, timeout, |v| {
        if !(v["summary"].is_string() && v["sections"].is_array()) {
            bail!("claude returned no summary and sections");
        }
        Ok(json!({"summary": v["summary"], "sections": v["sections"]}))
    })
}

/// The steps whose lines lie inside 1..=lines.
fn steps_within(steps: &Value, lines: i64) -> Value {
    let ok = |s: &&Value| matches!((s["start"].as_i64(), s["end"].as_i64()), (Some(b), Some(e)) if 1 <= b && b <= e && e <= lines);
    Value::Array(steps.as_array().map(|s| s.iter().filter(ok).cloned().collect()).unwrap_or_default())
}

/// The cache key of one question: prompt version, model, prompt and input.
fn key(prompt: &str, input: &str) -> String {
    // ponytail: DefaultHasher is not stable across Rust releases; a stale cache only costs one re-summary per item
    let mut h = std::collections::hash_map::DefaultHasher::new();
    (PROMPT_VERSION, MODEL, prompt, input).hash(&mut h);
    format!("{:016x}", h.finish())
}

/// The cached answer to `prompt` on `input`, or Claude's, shaped by `shape` and then cached; `secs` and `cached` added.
#[allow(clippy::too_many_arguments)]
fn ask(
    conn: &Connection,
    bin: &str,
    file: &Path,
    prompt: &str,
    schema: &str,
    input: &str,
    timeout: Duration,
    shape: impl Fn(&Value) -> Result<Value>,
) -> Result<Value> {
    let hash = key(prompt, input);
    let hit: Option<String> =
        conn.query_row("SELECT json FROM pseudo_cache WHERE hash=?", [&hash], |r| r.get(0)).optional()?;
    if let Some(mut v) = hit.and_then(|j| serde_json::from_str::<Value>(&j).ok()) {
        v["cached"] = json!(true);
        return Ok(v);
    }
    let start = Instant::now();
    let args = ["--setting-sources", "project", "--strict-mcp-config", "--output-format", "json", "--json-schema", schema, prompt];
    let out = run_claude(MODEL, bin, &args, input, file.parent(), timeout)?;
    let reply: Value = serde_json::from_str(&out).map_err(|e| anyhow!("claude replied with non-JSON: {e}"))?;
    let mut v = shape(&reply["structured_output"]).map_err(|e| anyhow!("{e}: {}", reply["result"]))?;
    v["secs"] = json!(start.elapsed().as_secs_f64());
    conn.execute(
        "INSERT OR REPLACE INTO pseudo_cache(hash, prompt_version, json, created) VALUES(?,?,?,?)",
        params![hash, PROMPT_VERSION, v.to_string(), now_iso()],
    )?;
    v["cached"] = json!(false);
    Ok(v)
}

const REWRITE_TIMEOUT: Duration = Duration::from_secs(240);
const REWRITE_SCHEMA: &str = r##"{"type":"object","properties":{"code":{"type":"string"},"steps":{"type":"array","items":{"type":"object","properties":{"start":{"type":"integer"},"end":{"type":"integer"},"text":{"type":"string"},"depth":{"type":"integer"}},"required":["start","end","text","depth"]}}},"required":["code","steps"]}"##;

/// The reader changed the pseudocode of one function; Claude rewrites the function to match. Args: `path`, `ticket`,
/// `text` (the buffer), `start` and `end` (1-based lines of the function), `pseudo` (the function's pseudocode as the
/// reader now has it, one step per line, `>` marking the changed lines), `model` (sonnet by default).
/// Returns {code, steps, secs}: the new text of those lines and its steps, counted in that text.
pub fn rewrite(conn: &Connection, a: &Value) -> Result<Value> {
    rewrite_with(&panes::claude_bin()?, &resolve(conn, a)?, a, REWRITE_TIMEOUT)
}

fn rewrite_prompt(file: &Path, start: usize, end: usize, pseudo: &str) -> String {
    format!(
        "The file {} is on stdin with line numbers (`N| `). Lines {start} to {end} are one function. Its pseudocode, as the reader now wants it, one step per line (lines starting with `>` are the ones the reader changed):\n\n{pseudo}\n\nRewrite lines {start} to {end} so the function does what this pseudocode says. Change only what the changed steps require; keep names, style, indentation and comments otherwise. If the change needs a new parameter, a new import or a change elsewhere, do only what fits inside these lines and say nothing. Return `code`: the complete new text of those lines, without line numbers or code fences. Return `steps`: the function's pseudocode for the new code, one entry per step, with `start` and `end` counted in the returned code (1 = its first line), covering the body; use the reader's wording verbatim for every step, and `depth` 1 for an outcome of the step above.",
        file.display()
    )
}

fn rewrite_with(bin: &str, file: &Path, a: &Value, timeout: Duration) -> Result<Value> {
    let text = crate::tools::str_arg(a, "text")?;
    let pseudo = crate::tools::str_arg(a, "pseudo")?;
    let (start, end) = (a["start"].as_u64().unwrap_or(0) as usize, a["end"].as_u64().unwrap_or(0) as usize);
    let prompt = rewrite_prompt(file, start, end, &pseudo);
    let model = crate::tools::opt_str(a, "model").unwrap_or_else(|| "sonnet".into());
    let args = ["--setting-sources", "project", "--strict-mcp-config", "--output-format", "json", "--json-schema", REWRITE_SCHEMA, prompt.as_str()];
    let t = Instant::now();
    let out = run_claude(&model, bin, &args, &numbered(&text), file.parent(), timeout)?;
    let reply: Value = serde_json::from_str(&out).map_err(|e| anyhow!("claude replied with non-JSON: {e}"))?;
    let v = &reply["structured_output"];
    let Some(code) = v["code"].as_str() else { bail!("claude returned no code: {}", reply["result"]) };
    let lines = code.lines().count() as i64;
    Ok(json!({"code": code, "steps": steps_within(&v["steps"], lines), "secs": t.elapsed().as_secs_f64()}))
}

/// A counting semaphore: `acquire` waits until fewer than `cap` permits are out.
pub(crate) struct Limiter {
    out: Mutex<usize>,
    freed: Condvar,
    cap: usize,
}

pub(crate) struct Permit<'a>(&'a Limiter);

impl Limiter {
    pub(crate) const fn new(cap: usize) -> Self {
        Self { out: Mutex::new(0), freed: Condvar::new(), cap }
    }

    pub(crate) fn acquire(&self) -> Permit<'_> {
        let mut out = self.out.lock().unwrap_or_else(|e| e.into_inner());
        while *out >= self.cap {
            out = self.freed.wait(out).unwrap_or_else(|e| e.into_inner());
        }
        *out += 1;
        Permit(self)
    }
}

impl Drop for Permit<'_> {
    fn drop(&mut self) {
        *self.0.out.lock().unwrap_or_else(|e| e.into_inner()) -= 1;
        self.0.freed.notify_one();
    }
}

/// Every `claude -p` the daemon starts holds one of these permits while it runs.
static CLAUDE: Limiter = Limiter::new(CLAUDE_PARALLEL);

/// Runs `claude -p` (no tools, no session) on `model` with `args` after those and `stdin` as input; returns its stdout
/// and kills it after `timeout`. `args` ends with the prompt. Waits for one of `CLAUDE_PARALLEL` slots first; the
/// timeout counts from the start of the process, not from the wait.
pub(crate) fn run_claude(
    model: &str,
    bin: &str,
    args: &[&str],
    stdin: &str,
    cwd: Option<&Path>,
    timeout: Duration,
) -> Result<String> {
    let _slot = CLAUDE.acquire();
    let mut cmd = Command::new(bin);
    cmd.args(["-p", "--model", model, "--tools", "", "--no-session-persistence"])
        .args(args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    if let Some(d) = cwd.filter(|d| d.is_dir()) {
        cmd.current_dir(d);
    }
    let mut child = cmd.spawn().map_err(|e| anyhow!("cannot run {bin}: {e}"))?;
    // pipes are drained on threads so a full pipe never stalls the child while we wait on it
    let mut pipe_in = child.stdin.take().ok_or_else(|| anyhow!("no stdin"))?;
    let input = stdin.to_string();
    std::thread::spawn(move || {
        let _ = pipe_in.write_all(input.as_bytes());
    });
    let (mut so, mut se) = (child.stdout.take().unwrap(), child.stderr.take().unwrap());
    let out = std::thread::spawn(move || {
        let mut s = String::new();
        let _ = so.read_to_string(&mut s);
        s
    });
    let err = std::thread::spawn(move || {
        let mut s = String::new();
        let _ = se.read_to_string(&mut s);
        s
    });
    let deadline = Instant::now() + timeout;
    let status = loop {
        if let Some(s) = child.try_wait()? {
            break s;
        }
        if Instant::now() >= deadline {
            let _ = child.kill();
            let _ = child.wait();
            bail!("claude timed out after {}s", timeout.as_secs_f64());
        }
        std::thread::sleep(Duration::from_millis(20));
    };
    let (out, err) = (out.join().unwrap_or_default(), err.join().unwrap_or_default());
    if !status.success() {
        bail!("claude exited with {status}: {}", err.trim());
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tickets;
    use crate::db::tempdir::Dir;
    use std::os::unix::fs::PermissionsExt;

    /// A stand-in claude that counts its calls in `<dir>/calls` and prints `reply`.
    fn fake(d: &Dir, reply: &str) -> String {
        let bin = d.path().join("claude");
        let script = format!("#!/bin/sh\necho x >> '{}/calls'\ncat > /dev/null\n{reply}\n", d.path().display());
        std::fs::write(&bin, script).unwrap();
        std::fs::set_permissions(&bin, std::fs::Permissions::from_mode(0o755)).unwrap();
        bin.to_string_lossy().into_owned()
    }

    fn calls(d: &Dir) -> usize {
        std::fs::read_to_string(d.path().join("calls")).map(|s| s.lines().count()).unwrap_or(0)
    }

    fn conn(d: &Dir) -> Connection {
        crate::db::open(&d.path().join("t.db")).unwrap()
    }

    const OK: &str = r#"echo '{"result":"","structured_output":{"head":"fn add(a, b)","outline":"adds","steps":[{"start":2,"end":2,"text":"a + b","depth":0},{"start":2,"end":9,"text":"past the end","depth":0}]}}'"#;
    const T: Duration = Duration::from_secs(10);

    #[test]
    fn an_item_is_asked_once_per_text_and_its_steps_stay_inside_it() {
        let d = Dir::new();
        let (c, bin) = (conn(&d), fake(&d, OK));
        let file = d.path().join("a.rs");
        let code = "fn add(a: i32, b: i32) -> i32 {\n    a + b\n}";
        let first = item_with(&c, &bin, &file, code, T).unwrap();
        assert_eq!((first["cached"].as_bool(), first["head"].as_str(), first["outline"].as_str()), (Some(false), Some("fn add(a, b)"), Some("adds")));
        assert_eq!(first["steps"].as_array().unwrap().len(), 1, "a step past the item's last line is dropped");
        assert!(first["secs"].as_f64().is_some());
        let second = item_with(&c, &bin, &file, code, T).unwrap();
        assert_eq!((second["cached"].as_bool(), second["steps"].clone()), (Some(true), first["steps"].clone()));
        assert_eq!(calls(&d), 1);
        // The cache is per item: another file holding the same function hits it, an edited function does not.
        item_with(&c, &bin, &d.path().join("b.rs"), code, T).unwrap();
        assert_eq!(calls(&d), 1);
        let edited = item_with(&c, &bin, &file, &code.replace("a + b", "b + a"), T).unwrap();
        assert_eq!((edited["cached"].as_bool(), calls(&d)), (Some(false), 2));
    }

    #[test]
    fn the_cache_key_is_the_prompt_and_the_text() {
        assert_eq!(key(ITEM_PROMPT, "x"), key(ITEM_PROMPT, "x"));
        assert_ne!(key(ITEM_PROMPT, "x"), key(ITEM_PROMPT, "y"));
        assert_ne!(key(ITEM_PROMPT, "x"), key(SECTIONS_PROMPT, "x"), "an item and a section list never share an answer");
    }

    #[test]
    fn sections_are_asked_from_the_item_list() {
        let d = Dir::new();
        let c = conn(&d);
        let bin = fake(&d, r#"echo '{"result":"","structured_output":{"summary":"math","sections":[{"start":1,"title":"Adding"}]}}'"#);
        let v = sections_with(&c, &bin, &d.path().join("a.rs"), "1| fn add(a, b)\n", T).unwrap();
        assert_eq!((v["summary"].as_str(), v["sections"][0]["title"].as_str()), (Some("math"), Some("Adding")));
        assert_eq!(sections_with(&c, &bin, &d.path().join("a.rs"), "1| fn add(a, b)\n", T).unwrap()["cached"], true);
        assert_eq!(calls(&d), 1);
    }

    #[test]
    fn garbage_and_empty_replies_error_and_are_not_cached() {
        let d = Dir::new();
        let c = conn(&d);
        let file = d.path().join("a.rs");
        let bin = fake(&d, "echo 'not json'");
        assert!(item_with(&c, &bin, &file, "fn a() {}", T).unwrap_err().to_string().contains("non-JSON"));
        let bin = fake(&d, r#"echo '{"result":"sorry"}'"#);
        assert!(item_with(&c, &bin, &file, "fn a() {}", T).unwrap_err().to_string().contains("sorry"));
        assert!(sections_with(&c, &bin, &file, "1| fn a()", T).is_err());
        let bin = fake(&d, "echo oops >&2; exit 3");
        assert!(item_with(&c, &bin, &file, "fn a() {}", T).unwrap_err().to_string().contains("oops"));
        let n: i64 = c.query_row("SELECT COUNT(*) FROM pseudo_cache", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 0);
    }

    #[test]
    fn a_slow_claude_times_out() {
        let d = Dir::new();
        let c = conn(&d);
        let bin = fake(&d, "sleep 5");
        let t = Instant::now();
        let e = item_with(&c, &bin, &d.path().join("a.rs"), "x", Duration::from_millis(300)).unwrap_err();
        assert!(e.to_string().contains("timed out") && t.elapsed() < Duration::from_secs(4), "{e}");
    }

    #[test]
    fn the_limiter_lets_at_most_cap_through_and_the_rest_wait() {
        use std::sync::atomic::{AtomicUsize, Ordering::SeqCst};
        static L: Limiter = Limiter::new(2);
        static NOW: AtomicUsize = AtomicUsize::new(0);
        static MAX: AtomicUsize = AtomicUsize::new(0);
        let threads: Vec<_> = (0..6)
            .map(|_| {
                std::thread::spawn(|| {
                    let _p = L.acquire();
                    MAX.fetch_max(NOW.fetch_add(1, SeqCst) + 1, SeqCst);
                    std::thread::sleep(Duration::from_millis(30));
                    NOW.fetch_sub(1, SeqCst);
                })
            })
            .collect();
        threads.into_iter().for_each(|t| t.join().unwrap());
        assert_eq!(MAX.load(SeqCst), 2);
        assert_eq!(*L.out.lock().unwrap(), 0, "every permit is given back");
    }

    #[test]
    fn a_rewrite_returns_the_code_and_only_the_steps_inside_it() {
        let d = Dir::new();
        let bin = fake(&d, r#"printf %s '{"result":"","structured_output":{"code":"fn a() {\n    b();\n}","steps":[{"start":2,"end":2,"text":"call b","depth":0},{"start":2,"end":9,"text":"too long","depth":0},{"start":0,"end":1,"text":"zero","depth":0}]}}'"#);
        let a = json!({"text": "fn a() {}\n", "start": 1, "end": 1, "pseudo": "> call b"});
        let v = rewrite_with(&bin, &d.path().join("a.rs"), &a, Duration::from_secs(10)).unwrap();
        assert_eq!(v["code"], "fn a() {\n    b();\n}");
        assert_eq!(v["steps"].as_array().unwrap().len(), 1);
        assert_eq!(v["steps"][0]["text"], "call b");
    }

    #[test]
    fn a_rewrite_without_code_or_json_errors() {
        let d = Dir::new();
        let a = json!({"text": "x\n", "start": 1, "end": 1, "pseudo": "p"});
        let f = d.path().join("a.rs");
        let t = Duration::from_secs(10);
        let bin = fake(&d, "echo 'not json'");
        assert!(rewrite_with(&bin, &f, &a, t).unwrap_err().to_string().contains("non-JSON"));
        let bin = fake(&d, r#"echo '{"result":"no"}'"#);
        assert!(rewrite_with(&bin, &f, &a, t).unwrap_err().to_string().contains("no code"));
        assert!(rewrite_with(&bin, &f, &json!({"text": "x"}), t).is_err(), "pseudo is required");
    }

    #[test]
    fn the_rewrite_prompt_carries_the_range_and_the_pseudocode() {
        let p = rewrite_prompt(Path::new("/r/a.rs"), 3, 9, "> swap instead of fail\nload");
        assert!(p.contains("/r/a.rs") && p.contains("Lines 3 to 9") && p.contains("> swap instead of fail\nload"));
    }

    #[test]
    fn paths_are_absolute_or_relative_to_a_tickets_repo() {
        let d = Dir::new();
        let c = conn(&d);
        c.execute("INSERT INTO repos(name,path) VALUES('demo', '/repo')", []).unwrap();
        let key =
            tickets::create(&c, tickets::NewTicket { repo: "demo".into(), title: "T".into(), ..Default::default() })
                .unwrap();
        assert_eq!(resolve(&c, &json!({"path": "/x/a.rs"})).unwrap(), Path::new("/x/a.rs"));
        assert_eq!(resolve(&c, &json!({"ticket": key, "path": "src/a.rs"})).unwrap(), Path::new("/repo/src/a.rs"));
        assert!(resolve(&c, &json!({"path": "src/a.rs"})).is_err());
        assert!(resolve(&c, &json!({"ticket": key, "path": "../a.rs"})).is_err());
        assert!(resolve(&c, &json!({})).is_err());
    }
}
