//! The last wishlang cycle of a repo: the journal's tip when Claude made it, and which lines of a buffer it wrote.
use crate::code_lines::{git, parse_blame, Scratch};
use crate::workbench::repo_root;
use anyhow::{anyhow, bail, Result};
use rusqlite::Connection;
use serde_json::{json, Value};
use std::path::Path;

const CLAUDE: &str = "claude@wishlang";

/// The journal ref of the current branch. The branch comes from `symbolic-ref`, which also works before the first commit.
fn journal(root: &Path) -> Result<Option<String>> {
    let head = git(root, &["symbolic-ref", "--short", "HEAD"])?;
    if !head.status.success() {
        return Ok(None);
    }
    let branch = String::from_utf8_lossy(&head.stdout).trim().to_string();
    let refs = git(root, &["for-each-ref", "--format=%(refname)", "refs/wish"])?;
    let wanted = format!("/journal/{branch}");
    Ok(String::from_utf8_lossy(&refs.stdout).lines().find(|r| r.ends_with(&wanted)).map(String::from))
}

/// `wish.last_cycle {ticket, path, text}`.
pub fn last_cycle(conn: &Connection, a: &Value) -> Result<Value> {
    let root = repo_root(conn, &crate::tools::str_arg(a, "ticket")?)?;
    let path = crate::tools::str_arg(a, "path")?;
    if Path::new(&path).is_absolute() || path.split('/').any(|c| c == "..") {
        bail!("path must stay inside the repo");
    }
    let text = a["text"].as_str().ok_or_else(|| anyhow!("text required"))?;
    let none = json!({"cycle": null});
    let Some(journal) = journal(&root)? else { return Ok(none) };
    let log = git(&root, &["log", "-1", "--format=%H%x1f%ae%x1f%B", &journal])?;
    let out = String::from_utf8_lossy(&log.stdout);
    let mut parts = out.splitn(3, '\u{1f}');
    let (Some(sha), Some(email), Some(message)) = (parts.next(), parts.next(), parts.next()) else { return Ok(none) };
    if email != CLAUDE {
        return Ok(none);
    }
    let sha = sha.trim();
    let files = git(&root, &["show", "--name-only", "--format=", sha])?;
    let files: Vec<&str> = std::str::from_utf8(&files.stdout)?.lines().filter(|l| !l.is_empty()).collect();
    let buffer = Scratch::new("cycle", text)?;
    let blame = git(&root, &["blame", "--porcelain", "--contents", &buffer.0.to_string_lossy(), &journal, "--", &path])?;
    let lines: Vec<usize> = if blame.status.success() {
        let b = parse_blame(&String::from_utf8_lossy(&blame.stdout));
        b.lines.iter().enumerate().filter(|(_, c)| c.as_deref() == Some(sha)).map(|(i, _)| i).collect()
    } else {
        vec![]
    };
    Ok(json!({"cycle": true, "journal": journal, "sha": sha, "message": message.trim_end(), "files": files, "lines": lines}))
}

#[cfg(test)]
mod tests {
    use crate::db::tempdir::Dir;
    use crate::tools::call;
    use crate::{ctx::Ctx, tickets, tmux::Tmux};
    use serde_json::json;
    use std::path::Path;
    use std::process::Command;

    fn git_as(repo: &Path, who: &str, args: &[&str]) {
        let o = Command::new("git")
            .args(["-c", &format!("user.name={who}"), "-c", &format!("user.email={who}@wishlang"), "-c", "commit.gpgsign=false"])
            .args(args)
            .current_dir(repo)
            .output()
            .unwrap();
        assert!(o.status.success(), "{args:?}: {}", String::from_utf8_lossy(&o.stderr));
    }

    /// A repo with no commits on its branch and a journal on `refs/wish/journal/<branch>`: your save, then a Claude cycle.
    fn fixture() -> (Dir, Ctx, String) {
        let d = Dir::new();
        let repo = d.path().join("fx");
        std::fs::create_dir_all(repo.join("src")).unwrap();
        git_as(&repo, "human", &["init", "-q", "-b", "main"]);
        let journal = |who: &str, body: &str, msg: &str| {
            std::fs::write(repo.join("src/a.rs"), body).unwrap();
            // the journal is its own chain: commit on a side branch, then point the ref at it
            git_as(&repo, who, &["add", "src/a.rs"]);
            git_as(&repo, who, &["commit", "-q", "-m", msg]);
        };
        journal("human", "fn a() {}\n", "save");
        journal("claude", "fn a() {}\nfn b() {}\n", "cycle ok: added b\n\nTriggered-by:\nsrc/a.rs: +fn a() {}\n");
        let tip = String::from_utf8(Command::new("git").args(["rev-parse", "HEAD"]).current_dir(&repo).output().unwrap().stdout).unwrap();
        git_as(&repo, "human", &["update-ref", "refs/wish/journal/main", tip.trim()]);
        // back to a branch with no commits: the journal is all there is
        git_as(&repo, "human", &["checkout", "-q", "--orphan", "empty"]);
        git_as(&repo, "human", &["branch", "-q", "-D", "main"]);
        git_as(&repo, "human", &["update-ref", "refs/wish/journal/empty", tip.trim()]);
        let c = Ctx::for_test(d.path(), Tmux::private("wish-cycle"));
        let conn = c.db().unwrap();
        conn.execute("INSERT INTO repos(name,path) VALUES('fx', ?)", [repo.to_string_lossy()]).unwrap();
        let key = tickets::create(&conn, tickets::NewTicket { repo: "fx".into(), title: "T".into(), ..Default::default() }).unwrap();
        (d, c, key)
    }

    #[test]
    fn the_journal_tip_and_the_lines_it_wrote_come_back_on_a_branch_without_commits() {
        let (_d, c, k) = fixture();
        // your buffer adds a line of its own at the end
        let r = call(&c, "wish.last_cycle", json!({"ticket": k, "path": "src/a.rs", "text": "fn a() {}\nfn b() {}\nlet mine = 1;\n"})).unwrap();
        assert_eq!(r["cycle"], true, "{r}");
        assert_eq!(r["journal"], "refs/wish/journal/empty");
        assert_eq!(r["lines"], json!([1]), "only fn b() was written by the cycle: {r}");
        assert!(r["message"].as_str().unwrap().contains("Triggered-by:\nsrc/a.rs: +fn a() {}"));
        assert_eq!(r["files"], json!(["src/a.rs"]));
    }

    #[test]
    fn a_repo_without_a_journal_has_no_cycle() {
        let (d, c, k) = fixture();
        Command::new("git").args(["update-ref", "-d", "refs/wish/journal/empty"]).current_dir(d.path().join("fx")).output().unwrap();
        assert_eq!(call(&c, "wish.last_cycle", json!({"ticket": k, "path": "src/a.rs", "text": ""})).unwrap(), json!({"cycle": null}));
    }

    #[test]
    fn a_tip_that_is_your_save_is_no_cycle() {
        let (d, c, k) = fixture();
        let repo = d.path().join("fx");
        let human = String::from_utf8(Command::new("git").args(["rev-parse", "refs/wish/journal/empty~1"]).current_dir(&repo).output().unwrap().stdout).unwrap();
        git_as(&repo, "human", &["update-ref", "refs/wish/journal/empty", human.trim()]);
        assert_eq!(call(&c, "wish.last_cycle", json!({"ticket": k, "path": "src/a.rs", "text": "fn a() {}\n"})).unwrap(), json!({"cycle": null}));
    }

    #[test]
    fn bad_calls_error() {
        let (_d, c, k) = fixture();
        assert!(call(&c, "wish.last_cycle", json!({"ticket": k, "path": "../x", "text": ""})).is_err());
        assert!(call(&c, "wish.last_cycle", json!({"ticket": k, "path": "src/a.rs"})).is_err());
    }
}
