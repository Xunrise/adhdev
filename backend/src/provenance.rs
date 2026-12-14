//! Who wrote each line of a buffer: Claude or you. Blames the buffer as sent on the repo's wishlang journal
//! (`refs/wish/<prefix>journal/<branch>`, Claude's commits are authored `claude@wishlang`) when there is one,
//! else on HEAD, where commits co-authored by Claude count as Claude. Lines not in a commit yet are yours.
use crate::workbench::repo_root;
use anyhow::{anyhow, bail, Result};
use rusqlite::Connection;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::io::Write;
use std::path::{Component, Path};
use std::process::{Command, Stdio};

const CLAUDE_MAIL: &str = "claude@wishlang";

/// Stdout of `git args` in `root` with `stdin` fed in; `None` when git fails (no repo, no HEAD, unknown path).
fn git(root: &Path, args: &[&str], stdin: &str) -> Option<String> {
    let mut child = Command::new("git")
        .args(args)
        .current_dir(root)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    // a writer thread, so a big buffer cannot fill the pipe while git is still writing its output
    let mut pipe = child.stdin.take()?;
    let input = stdin.to_string();
    let w = std::thread::spawn(move || pipe.write_all(input.as_bytes()));
    let out = child.wait_with_output().ok()?;
    let _ = w.join();
    out.status.success().then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

/// The journal ref of the current branch that covers `rel` (repo-relative), longest project prefix first.
/// `None` when HEAD is detached or the repo has no journal for the branch. Also used by wishlang-aware code.
pub fn journal_ref(root: &Path, rel: &str) -> Option<String> {
    let branch = git(root, &["symbolic-ref", "--short", "HEAD"], "")?.trim().to_string();
    let suffix = format!("journal/{branch}");
    let refs = git(root, &["for-each-ref", "--format=%(refname)", "refs/wish/"], "")?;
    refs.lines()
        .filter_map(|r| {
            let prefix = r.strip_prefix("refs/wish/")?.strip_suffix(&suffix)?;
            let covers = prefix.is_empty() || (prefix.ends_with('/') && rel.starts_with(prefix));
            covers.then(|| (prefix.len(), r.to_string()))
        })
        .max()
        .map(|(_, r)| r)
}

/// The commits among `mails` (sha → author mail) that Claude wrote: authored as `claude@wishlang`, or with a
/// `Co-Authored-By` trailer naming Claude. One `git show` reads every message, not one per commit.
fn claude_commits(root: &Path, mails: &HashMap<String, String>) -> HashSet<String> {
    let mut out: HashSet<String> =
        mails.iter().filter(|(_, m)| m.contains(CLAUDE_MAIL)).map(|(s, _)| s.clone()).collect();
    let rest: Vec<&str> = mails.keys().filter(|s| !out.contains(*s)).map(String::as_str).collect();
    if rest.is_empty() {
        return out;
    }
    let mut args = vec!["show", "-s", "--format=%H%n%B%x00"];
    args.extend(rest);
    let Some(log) = git(root, &args, "") else { return out };
    for entry in log.split('\0') {
        let Some((sha, body)) = entry.trim_start_matches('\n').split_once('\n') else { continue };
        let trailer = body.lines().any(|l| {
            let l = l.to_ascii_lowercase();
            l.starts_with("co-authored-by:") && l.contains("claude")
        });
        if trailer {
            out.insert(sha.to_string());
        }
    }
    out
}

/// One entry per editor line of `text` (a trailing newline starts an empty last line): whether Claude wrote it
/// and the commit it comes from (`None` while uncommitted). Everything is yours when there is nothing to blame.
pub fn blame(root: &Path, rel: &str, text: &str) -> Vec<(bool, Option<String>)> {
    let n = text.split('\n').count();
    let rev = journal_ref(root, rel).unwrap_or_else(|| "HEAD".into());
    let mut shas: Vec<Option<String>> = Vec::with_capacity(n);
    // every committed sha, with its author mail (porcelain gives it on a commit's first line only)
    let mut mails: HashMap<String, String> = HashMap::new();
    if let Some(out) = git(root, &["blame", "--porcelain", "--contents", "-", &rev, "--", rel], text) {
        let mut sha = String::new();
        for l in out.lines() {
            if l.starts_with('\t') {
                shas.push((!sha.bytes().all(|b| b == b'0')).then(|| sha.clone()));
            } else if let Some(mail) = l.strip_prefix("author-mail ") {
                if !sha.bytes().all(|b| b == b'0') {
                    mails.insert(sha.clone(), mail.to_string());
                }
            } else if l.len() > 40 && l.as_bytes()[40] == b' ' && l[..40].bytes().all(|b| b.is_ascii_hexdigit()) {
                sha = l[..40].to_string();
                if !sha.bytes().all(|b| b == b'0') {
                    mails.entry(sha.clone()).or_default();
                }
            }
        }
    }
    let claude = claude_commits(root, &mails);
    let mut lines: Vec<(bool, Option<String>)> =
        shas.into_iter().map(|s| (s.as_ref().is_some_and(|s| claude.contains(s)), s)).collect();
    lines.resize(n, (false, None));
    lines
}

/// What `blame` blamed on, for the editor's legend: the journal ref without `refs/wish/`, or the commit trailers.
pub fn source(root: &Path, rel: &str) -> String {
    match journal_ref(root, rel) {
        Some(r) => format!("wishlang journal · {}", r.strip_prefix("refs/wish/").unwrap_or(&r)),
        None => "commits with a Claude co-author".into(),
    }
}

/// `code.provenance`: `path` is relative to the ticket's repo (or absolute inside it).
pub fn provenance(conn: &Connection, a: &Value) -> Result<Value> {
    let root = repo_root(conn, &crate::tools::str_arg(a, "ticket")?)?;
    let path = crate::tools::str_arg(a, "path")?;
    let text = crate::tools::str_arg(a, "text")?;
    let rel = Path::new(&path).strip_prefix(&root).unwrap_or(Path::new(&path));
    if rel.is_absolute() || rel.components().any(|c| matches!(c, Component::ParentDir)) {
        bail!("path must stay inside the repo");
    }
    let rel = rel.to_str().ok_or_else(|| anyhow!("path is not UTF-8"))?;
    let lines: Vec<Value> = blame(&root, rel, &text)
        .into_iter()
        .map(|(c, sha)| json!({"who": if c { "claude" } else { "you" }, "sha": sha}))
        .collect();
    Ok(json!({"lines": lines, "source": source(&root, rel)}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::tempdir::Dir;
    use crate::tools::call;
    use crate::{ctx::Ctx, tickets, tmux::Tmux};

    /// Runs git in `repo` as `mail`, returns stdout.
    fn git_as(repo: &Path, mail: &str, args: &[&str]) -> String {
        let out = Command::new("git")
            .args(["-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main"])
            .args(args)
            .current_dir(repo)
            .env("GIT_AUTHOR_NAME", "x")
            .env("GIT_AUTHOR_EMAIL", mail)
            .env("GIT_COMMITTER_NAME", "x")
            .env("GIT_COMMITTER_EMAIL", mail)
            .output()
            .unwrap();
        assert!(out.status.success(), "git {args:?}: {}", String::from_utf8_lossy(&out.stderr));
        String::from_utf8(out.stdout).unwrap().trim().to_string()
    }

    /// Writes `a.txt` and commits it as `mail`; returns the commit.
    fn commit(repo: &Path, mail: &str, body: &str, msg: &str) -> String {
        std::fs::write(repo.join("a.txt"), body).unwrap();
        git_as(repo, mail, &["add", "a.txt"]);
        git_as(repo, mail, &["commit", "-q", "-m", msg]);
        git_as(repo, mail, &["rev-parse", "HEAD"])
    }

    fn who(r: &[(bool, Option<String>)]) -> String {
        r.iter().map(|(c, _)| if *c { 'C' } else { 'y' }).collect()
    }

    fn repo() -> (Dir, std::path::PathBuf) {
        let d = Dir::new();
        let p = d.path().join("r");
        std::fs::create_dir_all(&p).unwrap();
        git_as(&p, "me@x", &["init", "-q"]);
        (d, p)
    }

    #[test]
    fn head_blame_counts_co_authored_commits_and_uncommitted_lines_are_yours() {
        let (_d, r) = repo();
        let first = commit(&r, "me@x", "one\ntwo\n", "mine");
        let second =
            commit(&r, "me@x", "one\ntwo\nthree\n", "ai\n\nCo-Authored-By: Claude Opus <noreply@anthropic.com>");
        let got = blame(&r, "a.txt", "one\ntwo\nthree\nfour\n");
        // four lines, then the empty last line a trailing newline starts
        assert_eq!(who(&got), "yyCyy");
        assert_eq!(got[0].1.as_deref(), Some(first.as_str()));
        assert_eq!(got[2].1.as_deref(), Some(second.as_str()));
        assert_eq!(got[3].1, None);
    }

    #[test]
    fn an_edited_line_in_a_claude_commit_is_yours() {
        let (_d, r) = repo();
        commit(&r, "me@x", "a\nb\n", "mine\n\nCo-Authored-By: Claude <c@x>");
        assert_eq!(who(&blame(&r, "a.txt", "a\nB\n")), "Cyy");
    }

    #[test]
    fn a_repo_without_commits_is_all_yours() {
        let (_d, r) = repo();
        std::fs::write(r.join("a.txt"), "x\ny").unwrap();
        let got = blame(&r, "a.txt", "x\ny");
        assert_eq!(who(&got), "yy");
        assert!(got.iter().all(|l| l.1.is_none()));
        assert_eq!(blame(&r, "a.txt", "").len(), 1);
    }

    #[test]
    fn the_journal_wins_and_works_with_no_commit_on_head() {
        let (_d, r) = repo();
        let h = commit(&r, "human@wishlang", "a\nb\n", "save");
        let c = commit(&r, "claude@wishlang", "a\nb\nc\n", "cycle ok");
        // the journal on `main`, while HEAD is unborn: a branch without commits
        git_as(&r, "me@x", &["update-ref", "refs/wish/journal/main", &c]);
        git_as(&r, "me@x", &["symbolic-ref", "HEAD", "refs/heads/main"]);
        git_as(&r, "me@x", &["update-ref", "-d", "refs/heads/main"]);
        git_as(&r, "me@x", &["branch", "-q", "other", &h]);
        assert!(git(&r, &["rev-parse", "HEAD"], "").is_none());
        let got = blame(&r, "a.txt", "a\nb\nc\nd\n");
        assert_eq!(who(&got), "yyCyy");
        assert_eq!(got[2].1.as_deref(), Some(c.as_str()));
        // another branch has no journal: HEAD blame, where the author mail alone does not count
        git_as(&r, "me@x", &["symbolic-ref", "HEAD", "refs/heads/other"]);
        assert_eq!(who(&blame(&r, "a.txt", "a\nb\n")), "yyy");
    }

    #[test]
    fn a_prefixed_journal_covers_only_its_project() {
        let (_d, r) = repo();
        commit(&r, "me@x", "a\n", "init");
        git_as(&r, "me@x", &["update-ref", "refs/wish/app/journal/main", "HEAD"]);
        git_as(&r, "me@x", &["update-ref", "refs/wish/journal/main", "HEAD"]);
        assert_eq!(journal_ref(&r, "app/src/x.rs").as_deref(), Some("refs/wish/app/journal/main"));
        assert_eq!(journal_ref(&r, "other/x.rs").as_deref(), Some("refs/wish/journal/main"));
        git_as(&r, "me@x", &["update-ref", "-d", "refs/wish/journal/main"]);
        assert_eq!(journal_ref(&r, "other/x.rs"), None);
        git_as(&r, "me@x", &["checkout", "-q", "--detach"]);
        assert_eq!(journal_ref(&r, "app/x.rs"), None);
    }

    #[test]
    fn the_tool_resolves_the_ticket_repo_and_rejects_escapes() {
        let (d, r) = repo();
        commit(&r, "me@x", "a\n", "mine\n\nCo-authored-by: Claude <c@x>");
        let c = Ctx::for_test(d.path(), Tmux::private("provenance-unit"));
        let conn = c.db().unwrap();
        conn.execute("INSERT INTO repos(name,path) VALUES('fx', ?)", [r.to_string_lossy()]).unwrap();
        let k =
            tickets::create(&conn, tickets::NewTicket { repo: "fx".into(), title: "T".into(), ..Default::default() })
                .unwrap();
        for p in ["a.txt".to_string(), r.join("a.txt").to_string_lossy().into_owned()] {
            let v = call(&c, "code.provenance", json!({"ticket": k, "path": p, "text": "a\nb"})).unwrap();
            let l = v["lines"].as_array().unwrap();
            assert_eq!((l.len(), l[0]["who"].as_str(), l[1]["who"].as_str()), (2, Some("claude"), Some("you")), "{v}");
            assert!(l[0]["sha"].is_string() && l[1]["sha"].is_null());
            assert_eq!(v["source"], "commits with a Claude co-author");
        }
        git_as(&r, "me@x", &["update-ref", "refs/wish/app/journal/main", "HEAD"]);
        {
            let v = call(&c, "code.provenance", json!({"ticket": k, "path": "app/x.rs", "text": "a"})).unwrap();
            assert_eq!(v["source"], "wishlang journal · app/journal/main");
        }
        assert!(call(&c, "code.provenance", json!({"ticket": k, "path": "../x", "text": ""})).is_err());
        assert!(call(&c, "code.provenance", json!({"ticket": k, "path": "/etc/hosts", "text": ""})).is_err());
    }
}
