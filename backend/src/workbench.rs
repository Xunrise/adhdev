//! The ladder editor's workbench: run a ticket's repo checks and list its files. Only Cargo repos are known.
use crate::tickets;
use anyhow::{anyhow, bail, Result};
use rusqlite::Connection;
use serde_json::{json, Value};
use std::path::PathBuf;
use std::process::Command;
use std::time::Instant;

const TAIL_LINES: usize = 200;

/// The first thing worth showing from a cargo run: an `error[...]`/`error:` line, or a `panicked at` line, each
/// with the message line that follows when the line is only a header (ends in a colon). `None` on a pass.
pub fn first_error(output: &str) -> Option<String> {
    let lines: Vec<&str> = output.lines().collect();
    let i = lines.iter().position(|l| {
        l.starts_with("error[") || l.starts_with("error:") || (!l.starts_with(' ') && l.contains("panicked at"))
    })?;
    let head = lines[i].trim_end();
    Some(match lines.get(i + 1) {
        Some(next) if head.ends_with(':') && !next.trim().is_empty() => format!("{head}\n{}", next.trim_end()),
        _ => head.to_string(),
    })
}

fn tail(output: &str) -> String {
    let lines: Vec<&str> = output.lines().collect();
    lines[lines.len().saturating_sub(TAIL_LINES)..].join("\n")
}

/// The repo a "ticket" argument names: a ticket's own, or `repo:<name>` for the app's No task (a repo, no ticket).
pub(crate) fn repo_of(conn: &Connection, ticket: &str) -> Result<String> {
    match ticket.strip_prefix("repo:") {
        Some(name) => Ok(name.to_string()),
        None => Ok(tickets::get(conn, ticket)?.repo),
    }
}

/// The directory a "ticket" argument works in: its repo's path, or for `repo:<absolute path>` (a folder the app's picker
/// chose) that directory itself, when it exists.
pub(crate) fn repo_root(conn: &Connection, ticket: &str) -> Result<PathBuf> {
    if let Some(dir) = ticket.strip_prefix("repo:").filter(|d| d.starts_with('/')) {
        let dir = PathBuf::from(dir);
        if !dir.is_dir() {
            bail!("{} is not a directory", dir.display());
        }
        return Ok(dir);
    }
    let repo = repo_of(conn, ticket)?;
    let path = tickets::repo_path(conn, &repo)?.ok_or_else(|| anyhow!("repo {repo} has no path"))?;
    Ok(PathBuf::from(path))
}

/// Runs `kind` in the ticket's repo and returns {kind, ok, code, secs, output, first_error}.
pub fn run(conn: &Connection, a: &Value) -> Result<Value> {
    let ticket = crate::tools::str_arg(a, "ticket")?;
    let kind = crate::tools::str_arg(a, "kind")?;
    let args: Vec<String> = match kind.as_str() {
        "unit" => vec!["test".into(), crate::tools::str_arg(a, "test")?],
        "check" => vec!["check".into(), "--all-targets".into()],
        "test" => vec!["test".into()],
        "lint" => vec!["clippy".into(), "--all-targets".into()],
        _ => bail!("kind must be unit, check, test or lint"),
    };
    let root = repo_root(conn, &ticket)?;
    if !root.join("Cargo.toml").is_file() {
        bail!("{} has no Cargo.toml: only Cargo repos are supported", root.display());
    }
    let start = Instant::now();
    // a login shell, so the daemon finds cargo on the user's PATH; the args go in as "$@", never into the script
    let out = Command::new("/bin/zsh")
        .args(["-lc", r#"cargo "$@" 2>&1"#, "cargo"])
        .args(&args)
        .current_dir(&root)
        .output()?;
    let text = String::from_utf8_lossy(&out.stdout);
    Ok(json!({
        "kind": kind,
        "ok": out.status.success(),
        "code": out.status.code(),
        "secs": start.elapsed().as_secs_f64(),
        "output": tail(&text),
        "first_error": first_error(&text),
    }))
}

/// The repo's files, tracked or not yet tracked but not ignored.
pub fn files(conn: &Connection, ticket: &str) -> Result<Value> {
    let root = repo_root(conn, ticket)?;
    let out = Command::new("git")
        .args(["ls-files", "--cached", "--others", "--exclude-standard"])
        .current_dir(&root)
        .output()?;
    if !out.status.success() {
        bail!("git ls-files: {}", String::from_utf8_lossy(&out.stderr).trim());
    }
    let files: Vec<&str> = std::str::from_utf8(&out.stdout)?.lines().collect();
    Ok(json!({"files": files}))
}

/// What the branch changed, as {changes: {path: "M" | "A"}}: tracked files that differ from where the branch left
/// `main` (or `master`; else from HEAD), and files not yet tracked. Empty when the repo is not a git repo or has no commit.
pub fn changes(conn: &Connection, ticket: &str) -> Result<Value> {
    let root = repo_root(conn, ticket)?;
    let git = |args: &[&str]| -> Option<String> {
        let out = Command::new("git").args(args).current_dir(&root).output().ok()?;
        out.status.success().then(|| String::from_utf8_lossy(&out.stdout).into_owned())
    };
    let base = ["main", "master"]
        .iter()
        .find_map(|b| git(&["merge-base", b, "HEAD"]))
        .map_or_else(|| "HEAD".to_string(), |s| s.trim().to_string());
    let mut changes = serde_json::Map::new();
    for line in git(&["diff", "--name-status", &base]).unwrap_or_default().lines() {
        let mut parts = line.split('\t');
        // A rename lists both names: the new one is the file.
        if let (Some(status), Some(path)) = (parts.next(), parts.last()) {
            changes.insert(path.into(), json!(if status.starts_with('A') { "A" } else { "M" }));
        }
    }
    for path in git(&["ls-files", "--others", "--exclude-standard"]).unwrap_or_default().lines() {
        changes.insert(path.into(), json!("A"));
    }
    Ok(json!({"changes": changes}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::tempdir::Dir;
    use crate::tools::call;
    use crate::{ctx::Ctx, tmux::Tmux};

    const COMPILE_ERROR: &str = "    Checking fx v0.1.0 (/tmp/fx)
error[E0308]: mismatched types
 --> src/lib.rs:1:23
  |
1 | pub fn two() -> i32 { \"x\" }
  |                 ---   ^^^ expected `i32`, found `&str`
  |                 |
  |                 expected `i32` because of return type

For more information about this error, try `rustc --explain E0308`.
error: could not compile `fx` (lib) due to 1 previous error
";
    const PANIC: &str = "running 1 test
test tests::adds ... FAILED

failures:

---- tests::adds stdout ----

thread 'tests::adds' (4839585) panicked at src/lib.rs:5:17:
assertion `left == right` failed
  left: 2
 right: 3
note: run with `RUST_BACKTRACE=1` environment variable to display a backtrace

test result: FAILED. 0 passed; 1 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.00s

error: test failed, to rerun pass `--lib`
";
    const PASS: &str = "running 1 test
test tests::errors_are_fine ... ok

test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; finished in 0.00s
";

    #[test]
    fn first_error_reads_compile_errors_panics_and_passes() {
        assert_eq!(first_error(COMPILE_ERROR).as_deref(), Some("error[E0308]: mismatched types"));
        assert_eq!(
            first_error(PANIC).as_deref(),
            Some("thread 'tests::adds' (4839585) panicked at src/lib.rs:5:17:\nassertion `left == right` failed")
        );
        assert_eq!(first_error("error:\n  expected one of `;`\n").as_deref(), Some("error:\n  expected one of `;`"));
        assert_eq!(
            first_error("thread 'x' panicked at 'boom', src/lib.rs:1:1\n").as_deref(),
            Some("thread 'x' panicked at 'boom', src/lib.rs:1:1")
        );
        assert_eq!(first_error(PASS), None);
    }

    #[test]
    fn the_output_tail_is_capped() {
        let long: String = (0..500).map(|i| format!("line {i}\n")).collect();
        let t = tail(&long);
        assert_eq!((t.lines().count(), t.lines().last()), (TAIL_LINES, Some("line 499")));
    }

    fn crate_with(src: &str) -> (Dir, Ctx, String) {
        let d = Dir::new();
        let repo = d.path().join("fx");
        std::fs::create_dir_all(repo.join("src")).unwrap();
        std::fs::write(repo.join("Cargo.toml"), "[package]\nname = \"fx\"\nversion = \"0.1.0\"\nedition = \"2021\"\n")
            .unwrap();
        std::fs::write(repo.join("src/lib.rs"), src).unwrap();
        std::fs::write(repo.join(".gitignore"), "target\n").unwrap();
        let c = Ctx::for_test(d.path(), Tmux::private("workbench-unit"));
        let conn = c.db().unwrap();
        conn.execute("INSERT INTO repos(name,path) VALUES('fx', ?)", [repo.to_string_lossy()]).unwrap();
        let key =
            tickets::create(&conn, tickets::NewTicket { repo: "fx".into(), title: "T".into(), ..Default::default() })
                .unwrap();
        (d, c, key)
    }

    #[test]
    fn runs_cargo_in_the_ticket_repo() {
        let src = "pub fn two() -> i32 { 2 }\n#[cfg(test)]\nmod tests {\n    #[test]\n    fn adds() { assert_eq!(super::two(), 3); }\n    #[test]\n    fn fine() {}\n}\n";
        let (_d, c, k) = crate_with(src);
        let r = call(&c, "workbench.run", json!({"ticket": k, "kind": "unit", "test": "adds"})).unwrap();
        assert_eq!(r["ok"], false, "{r}");
        assert!(r["first_error"].as_str().unwrap().contains("panicked at src/lib.rs:5"), "{r}");
        let r = call(&c, "workbench.run", json!({"ticket": k, "kind": "unit", "test": "fine"})).unwrap();
        assert_eq!(
            (r["ok"].as_bool(), r["code"].as_i64(), r["first_error"].is_null()),
            (Some(true), Some(0), true),
            "{r}"
        );
        let r = call(&c, "workbench.run", json!({"ticket": k, "kind": "check"})).unwrap();
        assert_eq!(r["ok"], true, "{r}");
        assert!(r["secs"].as_f64().unwrap() >= 0.0);
    }

    #[test]
    fn a_compile_error_surfaces_as_first_error() {
        let (_d, c, k) = crate_with("pub fn two() -> i32 { \"x\" }\n");
        let r = call(&c, "workbench.run", json!({"ticket": k, "kind": "check"})).unwrap();
        assert_eq!(r["ok"], false);
        assert_eq!(r["first_error"], "error[E0308]: mismatched types", "{r}");
    }

    #[test]
    fn bad_runs_error() {
        let (d, c, k) = crate_with("");
        assert!(call(&c, "workbench.run", json!({"ticket": k, "kind": "unit"})).is_err(), "unit needs a test");
        assert!(call(&c, "workbench.run", json!({"ticket": k, "kind": "deploy"})).is_err());
        assert!(call(&c, "workbench.run", json!({"kind": "test"})).is_err());
        std::fs::remove_file(d.path().join("fx/Cargo.toml")).unwrap();
        let e = call(&c, "workbench.run", json!({"ticket": k, "kind": "test"})).unwrap_err();
        assert!(e.to_string().contains("Cargo.toml"), "{e}");
    }

    #[test]
    fn a_repo_key_stands_in_for_a_ticket() {
        let (d, c, _k) = crate_with("");
        assert!(Command::new("git").arg("init").arg("-q").current_dir(d.path().join("fx")).status().unwrap().success());
        let r = call(&c, "workbench.files", json!({"ticket": "repo:fx"})).unwrap();
        assert!(r["files"].as_array().unwrap().iter().any(|f| f == "Cargo.toml"), "{r}");
        assert!(call(&c, "workbench.files", json!({"ticket": "repo:nope"})).is_err());
    }

    #[test]
    fn a_repo_key_can_be_an_absolute_folder() {
        let (d, c, _k) = crate_with("");
        let fx = d.path().join("fx");
        assert!(Command::new("git").arg("init").arg("-q").current_dir(&fx).status().unwrap().success());
        let r = call(&c, "workbench.files", json!({"ticket": format!("repo:{}", fx.display())})).unwrap();
        assert!(r["files"].as_array().unwrap().iter().any(|f| f == "Cargo.toml"), "{r}");
        let e = call(&c, "workbench.files", json!({"ticket": format!("repo:{}", d.path().join("gone").display())})).unwrap_err();
        assert!(e.to_string().contains("not a directory"), "{e}");
    }

    #[test]
    fn files_lists_tracked_and_untracked_but_not_ignored() {
        let (d, c, k) = crate_with("");
        let repo = d.path().join("fx");
        let git = |args: &[&str]| {
            assert!(Command::new("git").args(args).current_dir(&repo).output().unwrap().status.success())
        };
        git(&["init", "-q"]);
        git(&["add", "Cargo.toml"]);
        std::fs::create_dir_all(repo.join("target")).unwrap();
        std::fs::write(repo.join("target/junk"), "").unwrap();
        let r = call(&c, "workbench.files", json!({"ticket": k})).unwrap();
        let mut got: Vec<&str> = r["files"].as_array().unwrap().iter().filter_map(Value::as_str).collect();
        got.sort();
        assert_eq!(got, [".gitignore", "Cargo.toml", "src/lib.rs"]);
    }

    #[test]
    fn changes_lists_edits_since_main_and_untracked_files() {
        let (d, c, k) = crate_with("");
        let repo = d.path().join("fx");
        let git = |args: &[&str]| {
            let o = Command::new("git").args(args).current_dir(&repo).output().unwrap();
            assert!(o.status.success(), "{args:?}: {}", String::from_utf8_lossy(&o.stderr));
        };
        git(&["init", "-q", "-b", "main"]);
        git(&["-c", "user.name=t", "-c", "user.email=t@t", "add", "."]);
        git(&["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "base"]);
        git(&["checkout", "-qb", "feature"]);
        std::fs::write(repo.join("added.rs"), "").unwrap();
        git(&["add", "added.rs"]);
        git(&["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "add"]);
        std::fs::write(repo.join("src/lib.rs"), "pub fn x() {}\n").unwrap();
        std::fs::write(repo.join("loose.txt"), "").unwrap();
        let r = call(&c, "workbench.changes", json!({"ticket": k})).unwrap();
        assert_eq!(r["changes"], json!({"added.rs": "A", "src/lib.rs": "M", "loose.txt": "A"}));
    }
}
