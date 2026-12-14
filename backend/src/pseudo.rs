//! Pseudocode view of a file: Claude (`claude -p`, haiku, no tools) returns nested line ranges with one-line
//! summaries. Results are cached by a hash of the prompt version and the file content.
use crate::util::now_iso;
use crate::panes;
use anyhow::{anyhow, bail, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::hash::{Hash, Hasher};
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

/// Bump when the prompt or schema changes, so old cache entries stop matching.
const PROMPT_VERSION: &str = "2";
const MODEL: &str = "haiku";
const TIMEOUT: Duration = Duration::from_secs(180);

const PROMPT: &str = r#"You turn a source file into pseudocode for a reader who wants to understand what it does without reading the code. The file is on stdin with line numbers (`N| `).

Return three nested levels, with 1-based inclusive line ranges taken from the numbers shown:
- `summary`: one sentence, at most 15 words, saying what the file is for.
- `sections`: the file's parts in order (a type with its impl, a group of related functions, the tests, a config block). `title` is a short heading of 2 to 6 words in plain language, like a chapter title. Leave out imports.
- each section's `items`: its functions, methods, types and constants, in order. `head` is the declaration cut down to name and parameter names, in the file's own syntax but without types: `fn load(conn, key)`, `struct Context`, `const LIMIT`. `outline` is one plain sentence, at most 90 characters, saying what it does and what comes out of it.
- each function's `steps`: its body cut into steps that cover every statement exactly once, in order, as runs of consecutive lines. A step is one action or decision a domain expert would name; aim for 2 to 8 code lines per step and always fewer steps than statements. Each step is ONE line of pseudocode, at most 90 characters, lowercase start, terse: arrows (→) for results, `;` between actions, `|` between alternatives. Put a decision with its outcomes on one line when they fit ("no ticket → error NotFound"); otherwise give the decision its own step and each outcome a step with `depth` 1. Everything else is depth 0. Plumbing (null checks, logging, aliases, unwrapping, returning what was just built) never gets a step of its own: fold it into a neighbour. Keep domain words verbatim (names of types, statuses, errors, tables); drop language words. A call to a function of the same file reads as what that function does. Types and constants have no steps.

Sibling ranges must not overlap and must stay inside their parent."#;
const SCHEMA: &str = r##"{"type":"object","properties":{"summary":{"type":"string"},"sections":{"type":"array","items":{"type":"object","properties":{"start":{"type":"integer"},"end":{"type":"integer"},"title":{"type":"string"},"items":{"type":"array","items":{"type":"object","properties":{"start":{"type":"integer"},"end":{"type":"integer"},"head":{"type":"string"},"outline":{"type":"string"},"steps":{"type":"array","items":{"$ref":"#/$defs/step"}}},"required":["start","end","head","outline","steps"]}}},"required":["start","end","title","items"]}}},"required":["summary","sections"],"$defs":{"step":{"type":"object","properties":{"start":{"type":"integer"},"end":{"type":"integer"},"text":{"type":"string"},"depth":{"type":"integer"}},"required":["start","end","text","depth"]}}}"##;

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

pub fn summarise(conn: &Connection, a: &Value) -> Result<Value> {
    summarise_with(conn, &panes::claude_bin()?, &resolve(conn, a)?, TIMEOUT)
}

/// `bin` and `timeout` are parameters so tests need neither the environment nor 90 seconds.
fn summarise_with(conn: &Connection, bin: &str, file: &Path, timeout: Duration) -> Result<Value> {
    let text = std::fs::read_to_string(file).map_err(|e| anyhow!("{}: {e}", file.display()))?;
    // ponytail: DefaultHasher is not stable across Rust releases; a stale cache only costs one re-summary
    let mut h = std::collections::hash_map::DefaultHasher::new();
    (PROMPT_VERSION, MODEL, &text).hash(&mut h);
    let hash = format!("{:016x}", h.finish());
    let hit: Option<String> =
        conn.query_row("SELECT json FROM pseudo_cache WHERE hash=?", [&hash], |r| r.get(0)).optional()?;
    if let Some(mut v) = hit.and_then(|j| serde_json::from_str::<Value>(&j).ok()) {
        v["cached"] = json!(true);
        return Ok(v);
    }
    let numbered: String = text.lines().enumerate().map(|(i, l)| format!("{}| {l}\n", i + 1)).collect();
    let start = Instant::now();
    let out = claude(bin, &numbered, file.parent(), timeout)?;
    let reply: Value = serde_json::from_str(&out).map_err(|e| anyhow!("claude replied with non-JSON: {e}"))?;
    let v = &reply["structured_output"];
    if !(v["summary"].is_string() && v["sections"].is_array()) {
        bail!("claude returned no summary and sections: {}", reply["result"]);
    }
    let v = json!({"summary": v["summary"], "nodes": nodes(&v["sections"]), "secs": start.elapsed().as_secs_f64()});
    conn.execute(
        "INSERT OR REPLACE INTO pseudo_cache(hash, prompt_version, json, created) VALUES(?,?,?,?)",
        params![hash, PROMPT_VERSION, v.to_string(), now_iso()],
    )?;
    let mut v = v;
    v["cached"] = json!(false);
    Ok(v)
}

/// The wire shape the app reads: a section is a node titled by `summary`, its items are children with a `head` and the
/// outline as `summary`, their steps are children with a `depth`.
fn nodes(sections: &Value) -> Value {
    let range = |x: &Value| (x["start"].clone(), x["end"].clone());
    let list = |v: &Value| v.as_array().cloned().unwrap_or_default();
    let out: Vec<Value> = list(sections)
        .iter()
        .map(|sec| {
            let items: Vec<Value> = list(&sec["items"])
                .iter()
                .map(|it| {
                    let steps: Vec<Value> = list(&it["steps"])
                        .iter()
                        .map(|st| {
                            let (start, end) = range(st);
                            json!({"start": start, "end": end, "summary": st["text"], "depth": st["depth"], "children": []})
                        })
                        .collect();
                    let (start, end) = range(it);
                    json!({"start": start, "end": end, "summary": it["outline"], "head": it["head"], "children": steps})
                })
                .collect();
            let (start, end) = range(sec);
            json!({"start": start, "end": end, "summary": sec["title"], "children": items})
        })
        .collect();
    Value::Array(out)
}

/// The pseudocode call: the file on stdin, the schema and the prompt as arguments.
fn claude(bin: &str, stdin: &str, cwd: Option<&Path>, timeout: Duration) -> Result<String> {
    let args = ["--setting-sources", "project", "--strict-mcp-config", "--output-format", "json", "--json-schema", SCHEMA, PROMPT];
    run_claude(MODEL, bin, &args, stdin, cwd, timeout)
}

/// Runs `claude -p` (no tools, no session) on `model` with `args` after those and `stdin` as input; returns its stdout
/// and kills it after `timeout`. `args` ends with the prompt.
pub(crate) fn run_claude(
    model: &str,
    bin: &str,
    args: &[&str],
    stdin: &str,
    cwd: Option<&Path>,
    timeout: Duration,
) -> Result<String> {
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

    const OK: &str = r#"echo '{"result":"","structured_output":{"summary":"adds numbers","sections":[{"start":1,"end":2,"title":"Math","items":[{"start":1,"end":2,"head":"fn add(a, b)","outline":"adds","steps":[{"start":2,"end":2,"text":"a + b","depth":0}]}]}]}}'"#;

    #[test]
    fn a_miss_stores_the_reply_and_a_hit_does_not_call_claude() {
        let d = Dir::new();
        let (c, bin) = (conn(&d), fake(&d, OK));
        let file = d.path().join("a.rs");
        std::fs::write(&file, "fn a() {}\n").unwrap();
        let t = Duration::from_secs(10);
        let first = summarise_with(&c, &bin, &file, t).unwrap();
        assert_eq!((first["cached"].as_bool(), first["summary"].as_str()), (Some(false), Some("adds numbers")));
        let item = &first["nodes"][0]["children"][0];
        assert_eq!((first["nodes"][0]["summary"].as_str(), item["head"].as_str(), item["summary"].as_str()), (Some("Math"), Some("fn add(a, b)"), Some("adds")));
        let step = &item["children"][0];
        assert_eq!((step["summary"].as_str(), step["depth"].as_i64(), step["start"].as_i64()), (Some("a + b"), Some(0), Some(2)));
        assert!(first["secs"].as_f64().is_some());
        let second = summarise_with(&c, &bin, &file, t).unwrap();
        assert_eq!((second["cached"].as_bool(), second["summary"].as_str()), (Some(true), Some("adds numbers")));
        assert_eq!(calls(&d), 1);
        std::fs::write(&file, "fn a() {}\nfn b() {}\n").unwrap();
        assert_eq!(summarise_with(&c, &bin, &file, t).unwrap()["cached"], false, "new content is a new key");
        assert_eq!(calls(&d), 2);
    }

    #[test]
    fn garbage_and_empty_replies_error_and_are_not_cached() {
        let d = Dir::new();
        let c = conn(&d);
        let file = d.path().join("a.rs");
        std::fs::write(&file, "fn a() {}\n").unwrap();
        let t = Duration::from_secs(10);
        let bin = fake(&d, "echo 'not json'");
        assert!(summarise_with(&c, &bin, &file, t).unwrap_err().to_string().contains("non-JSON"));
        let bin = fake(&d, r#"echo '{"result":"sorry"}'"#);
        assert!(summarise_with(&c, &bin, &file, t).is_err());
        let bin = fake(&d, "echo oops >&2; exit 3");
        assert!(summarise_with(&c, &bin, &file, t).unwrap_err().to_string().contains("oops"));
        let n: i64 = c.query_row("SELECT COUNT(*) FROM pseudo_cache", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 0);
    }

    #[test]
    fn a_slow_claude_times_out() {
        let d = Dir::new();
        let c = conn(&d);
        let file = d.path().join("a.rs");
        std::fs::write(&file, "x\n").unwrap();
        let bin = fake(&d, "sleep 5");
        let t = Instant::now();
        let e = summarise_with(&c, &bin, &file, Duration::from_millis(300)).unwrap_err();
        assert!(e.to_string().contains("timed out") && t.elapsed() < Duration::from_secs(4), "{e}");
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
