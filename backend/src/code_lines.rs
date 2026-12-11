//! Per-line git facts for an editor buffer: which lines differ from HEAD and who last wrote the ones that do not.
//! The buffer is sent as it is on screen, so unsaved edits show too.
use crate::workbench::repo_root;
use anyhow::{anyhow, bail, Result};
use rusqlite::Connection;
use serde_json::{json, Map, Value};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::Command;

/// The buffer's text in a temp file, removed on drop.
struct Scratch(PathBuf);

impl Scratch {
    fn new(tag: &str, text: &str) -> Result<Self> {
        static N: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
        let n = N.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        let p = std::env::temp_dir().join(format!("adhd-{tag}-{}-{n}", std::process::id()));
        std::fs::write(&p, text)?;
        Ok(Scratch(p))
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

fn git(root: &Path, args: &[&str]) -> Result<std::process::Output> {
    Ok(Command::new("git").args(args).current_dir(root).output()?)
}

/// What differs, in 0-based buffer lines. `deleted` lines have removed text just above them.
#[derive(Debug, Default, PartialEq)]
pub struct Changes {
    pub added: Vec<usize>,
    pub modified: Vec<usize>,
    pub deleted: Vec<usize>,
}

fn range(spec: &str) -> Option<(usize, usize)> {
    let spec = spec.trim_start_matches(['-', '+']);
    match spec.split_once(',') {
        Some((a, b)) => Some((a.parse().ok()?, b.parse().ok()?)),
        None => Some((spec.parse().ok()?, 1)),
    }
}

/// Reads the hunk headers of a zero-context unified diff. A hunk that removes `b` lines and adds `d` marks
/// `min(b, d)` lines modified and the rest added; the removed surplus shows above the line that follows.
pub fn parse_hunks(diff: &str, total: usize) -> Changes {
    let mut out = Changes::default();
    let last = total.saturating_sub(1);
    for h in diff.lines().filter(|l| l.starts_with("@@ ")) {
        let mut parts = h.split_whitespace().skip(1);
        let (Some((_, b)), Some((c, d))) = (parts.next().and_then(range), parts.next().and_then(range)) else { continue };
        if d == 0 {
            out.deleted.push(c.min(last));
            continue;
        }
        let first = c - 1;
        let modified = b.min(d);
        out.modified.extend((first..first + modified).filter(|l| *l < total));
        out.added.extend((first + modified..first + d).filter(|l| *l < total));
        if b > d {
            out.deleted.push((first + d).min(last));
        }
    }
    out.deleted.dedup();
    out
}

#[derive(Debug, Clone)]
pub struct Commit {
    pub author: String,
    pub time: i64,
    pub summary: String,
}

/// Blame of the buffer against HEAD: the commit of each line (None where not committed), and the commits.
pub struct Blame {
    pub lines: Vec<Option<String>>,
    pub commits: HashMap<String, Commit>,
}

pub fn parse_blame(porcelain: &str) -> Blame {
    let mut out = Blame { lines: vec![], commits: HashMap::new() };
    let mut current = String::new();
    for l in porcelain.lines() {
        if let Some(content) = l.strip_prefix('\t') {
            let _ = content;
            out.lines.push(if current.bytes().all(|b| b == b'0') { None } else { Some(current.clone()) });
        } else if l.len() > 41 && l.as_bytes()[40] == b' ' && l[..40].bytes().all(|b| b.is_ascii_hexdigit()) {
            current = l[..40].to_string();
            out.commits.entry(current.clone()).or_insert(Commit { author: String::new(), time: 0, summary: String::new() });
        } else if let Some(c) = out.commits.get_mut(&current) {
            if let Some(v) = l.strip_prefix("author ") {
                c.author = v.to_string();
            } else if let Some(v) = l.strip_prefix("author-time ") {
                c.time = v.parse().unwrap_or(0);
            } else if let Some(v) = l.strip_prefix("summary ") {
                c.summary = v.to_string();
            }
        }
    }
    out
}

fn relative_path(a: &Value) -> Result<String> {
    let path = crate::tools::str_arg(a, "path")?;
    let p = Path::new(&path);
    if p.is_absolute() || p.components().any(|c| matches!(c, std::path::Component::ParentDir)) {
        bail!("path must stay inside the repo");
    }
    Ok(path)
}

/// `code.lines {ticket, path, text}`: {lines, added, modified, deleted, blame, commits}. `blame` has one entry per
/// buffer line (a commit id, or null for a line not in HEAD); `commits` maps ids to {author, time, summary}.
pub fn lines(conn: &Connection, a: &Value) -> Result<Value> {
    let root = repo_root(conn, &crate::tools::str_arg(a, "ticket")?)?;
    let path = relative_path(a)?;
    let text = a["text"].as_str().ok_or_else(|| anyhow!("text required"))?;
    let total = text.split('\n').count();
    let buffer = Scratch::new("buf", text)?;

    let head = git(&root, &["show", &format!("HEAD:{path}")])?;
    let mut changes = Changes::default();
    let mut blame = Blame { lines: vec![], commits: HashMap::new() };
    if head.status.success() {
        let old = Scratch::new("head", &String::from_utf8_lossy(&head.stdout))?;
        let diff = git(&root, &["diff", "--no-index", "--no-color", "--unified=0", "--", &old.0.to_string_lossy(), &buffer.0.to_string_lossy()])?;
        changes = parse_hunks(&String::from_utf8_lossy(&diff.stdout), total);
        let b = git(&root, &["blame", "--porcelain", "--contents", &buffer.0.to_string_lossy(), "HEAD", "--", &path])?;
        if b.status.success() {
            blame = parse_blame(&String::from_utf8_lossy(&b.stdout));
        }
    } else {
        // not in HEAD (a new file, or a repo with no commits): every line is new
        changes.added = (0..total).collect();
    }
    blame.lines.resize(total, None);
    let commits: Map<String, Value> = blame
        .commits
        .iter()
        .map(|(k, c)| (k.clone(), json!({"author": c.author, "time": c.time, "summary": c.summary})))
        .collect();
    Ok(json!({
        "lines": total,
        "added": changes.added,
        "modified": changes.modified,
        "deleted": changes.deleted,
        "blame": blame.lines,
        "commits": commits,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::tempdir::Dir;
    use crate::tools::call;
    use crate::{ctx::Ctx, tickets, tmux::Tmux};

    fn git_ok(repo: &Path, args: &[&str]) {
        let o = Command::new("git")
            .args(["-c", "user.name=Ada", "-c", "user.email=ada@example.com", "-c", "commit.gpgsign=false"])
            .args(args)
            .current_dir(repo)
            .output()
            .unwrap();
        assert!(o.status.success(), "{args:?}: {}", String::from_utf8_lossy(&o.stderr));
    }

    /// A repo with `src/a.txt` = the ten lines `l1`..`l10`, committed, and a ticket on it.
    fn fixture(commit: bool) -> (Dir, Ctx, String) {
        let d = Dir::new();
        let repo = d.path().join("fx");
        std::fs::create_dir_all(repo.join("src")).unwrap();
        let body: String = (1..=10).map(|i| format!("l{i}\n")).collect();
        std::fs::write(repo.join("src/a.txt"), body).unwrap();
        git_ok(&repo, &["init", "-q"]);
        if commit {
            git_ok(&repo, &["add", "."]);
            git_ok(&repo, &["commit", "-q", "-m", "first lines"]);
        }
        let c = Ctx::for_test(d.path(), Tmux::private("code-lines"));
        let conn = c.db().unwrap();
        conn.execute("INSERT INTO repos(name,path) VALUES('fx', ?)", [repo.to_string_lossy()]).unwrap();
        let key = tickets::create(&conn, tickets::NewTicket { repo: "fx".into(), title: "T".into(), ..Default::default() }).unwrap();
        (d, c, key)
    }

    fn ints(v: &Value) -> Vec<i64> {
        v.as_array().unwrap().iter().map(|x| x.as_i64().unwrap()).collect()
    }

    fn lines_of(c: &Ctx, k: &str, text: &str) -> Value {
        call(c, "code.lines", json!({"ticket": k, "path": "src/a.txt", "text": text})).unwrap()
    }

    #[test]
    fn hunks_become_added_modified_and_deleted_lines() {
        let diff = "@@ -2,0 +3,2 @@\n+x\n+y\n@@ -5 +7 @@\n-a\n+b\n@@ -9,3 +11,1 @@\n-a\n+b\n";
        let c = parse_hunks(diff, 20);
        assert_eq!((c.added, c.modified, c.deleted), (vec![2, 3], vec![6, 10], vec![11]));
        // a pure deletion shows above the line that follows it, clamped inside the buffer
        assert_eq!(parse_hunks("@@ -4,2 +3,0 @@\n", 10).deleted, vec![3]);
        assert_eq!(parse_hunks("@@ -4,2 +9,0 @@\n", 5).deleted, vec![4]);
    }

    #[test]
    fn an_unchanged_buffer_has_no_marks_and_all_lines_blamed() {
        let (_d, c, k) = fixture(true);
        let text: String = (1..=10).map(|i| format!("l{i}\n")).collect();
        let r = lines_of(&c, &k, &text);
        assert_eq!((r["lines"].as_i64(), r["added"].as_array().unwrap().len(), r["modified"].as_array().unwrap().len(), r["deleted"].as_array().unwrap().len()), (Some(11), 0, 0, 0));
        let sha = r["blame"][0].as_str().unwrap();
        assert_eq!(r["blame"].as_array().unwrap().iter().filter(|b| b.as_str() == Some(sha)).count(), 10);
        assert!(r["blame"][10].is_null(), "the empty line after the final newline has no commit");
        assert_eq!((r["commits"][sha]["author"].as_str(), r["commits"][sha]["summary"].as_str()), (Some("Ada"), Some("first lines")));
    }

    #[test]
    fn added_modified_and_deleted_lines_are_marked_and_uncommitted_ones_have_no_blame() {
        let (_d, c, k) = fixture(true);
        // l3 changed, l5 and l6 removed, a new line after l9
        let text = "l1\nl2\nL3\nl4\nl7\nl8\nl9\nnew\nl10\n";
        let r = lines_of(&c, &k, text);
        assert_eq!(ints(&r["modified"]), vec![2]);
        assert_eq!(ints(&r["added"]), vec![7]);
        assert_eq!(ints(&r["deleted"]), vec![4]);
        let blame = r["blame"].as_array().unwrap();
        assert_eq!(blame.len(), 10);
        assert!(blame[2].is_null() && blame[7].is_null(), "changed and new lines are not committed");
        assert!(blame[0].is_string() && blame[8].is_string());
    }

    #[test]
    fn a_file_not_in_head_is_all_added() {
        let (_d, c, k) = fixture(false);
        let r = lines_of(&c, &k, "a\nb\n");
        assert_eq!((ints(&r["added"]), r["blame"].as_array().unwrap().len(), r["commits"].as_object().unwrap().len()), (vec![0, 1, 2], 3, 0));
    }

    #[test]
    fn bad_calls_error() {
        let (_d, c, k) = fixture(true);
        assert!(call(&c, "code.lines", json!({"ticket": k, "path": "../x", "text": ""})).is_err());
        assert!(call(&c, "code.lines", json!({"ticket": k, "path": "/etc/passwd", "text": ""})).is_err());
        assert!(call(&c, "code.lines", json!({"ticket": k, "path": "src/a.txt"})).is_err());
        assert!(call(&c, "code.lines", json!({"path": "src/a.txt", "text": ""})).is_err());
    }
}
