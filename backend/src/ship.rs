//! Where a ticket's work is in git: its branch and worktree, how far ahead of the default branch it is, and, for a
//! project that ships by pull request, the PR.
use crate::ctx::Ctx;
use crate::projects;
use crate::tickets::{self, Ticket};
use crate::tools::key_in_branch;
use crate::util::git;
use anyhow::Result;
use rusqlite::Connection;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::Mutex;

/// A PR lookup is a network call: a ticket's is repeated at most this often (ms) while the app polls fights.
const PR_TTL_MS: i64 = 30_000;

/// Local branch names of a repo.
fn branches(repo: &str) -> Vec<String> {
    git(repo, &["for-each-ref", "--format=%(refname:short)", "refs/heads"]).lines().map(String::from).collect()
}

/// The worktree a branch is checked out in.
fn worktree_of(repo: &str, branch: &str) -> Option<String> {
    let list = git(repo, &["worktree", "list", "--porcelain"]);
    let want = format!("branch refs/heads/{branch}");
    list.split("\n\n")
        .find(|b| b.lines().any(|l| l == want))?
        .lines()
        .find_map(|l| l.strip_prefix("worktree "))
        .map(String::from)
}

/// Commits on `branch` that the default branch does not have.
fn ahead(repo: &str, default: &str, branch: &str) -> Option<i64> {
    git(repo, &["rev-list", "--count", &format!("{default}..{branch}")]).parse().ok()
}

/// The branch of a ticket: one with its key in the name, preferring one that is not a `proto/` branch.
fn branch_of(repo: &str, key: &str) -> Option<String> {
    let mine: Vec<String> = branches(repo).into_iter().filter(|b| key_in_branch(b).as_deref() == Some(key)).collect();
    mine.iter().find(|b| !b.starts_with("proto/")).or(mine.first()).cloned()
}

/// `gh pr view` of a branch: `{number, state}` (state OPEN, MERGED or CLOSED). None when `gh` is missing, not logged in
/// or the branch has no PR.
fn pr_of(repo: &str, branch: &str) -> Option<Value> {
    let out =
        crate::util::sh("gh", &["pr", "view", branch, "--json", "number,state"], Some(std::path::Path::new(repo)));
    serde_json::from_str::<Value>(&out).ok().filter(|v| v["number"].is_number())
}

/// `{key, repo_path, default, branch, worktree, ahead, merged, pr, state}` for a ticket; `state` is `proto` (no
/// feature branch yet, or only the prototype's), `unshipped` (commits not in the default branch), `pr_open`,
/// `shipped` or `leftover` (merged, but the branch is still there). When the ticket is in Ship, its PR is merged and
/// the ticket is not done, this closes it and defeats its boss.
pub fn where_is(ctx: &Ctx, conn: &Connection, key: &str) -> Result<Value> {
    where_with(ctx, conn, key, |repo, branch| pr_cached(ctx, key, repo, branch))
}

fn where_with(
    ctx: &Ctx,
    conn: &Connection,
    key: &str,
    pr_lookup: impl Fn(&str, &str) -> Option<Value>,
) -> Result<Value> {
    let t = tickets::get(conn, key)?;
    let Some(repo) = tickets::repo_path(conn, &t.repo)? else {
        return Ok(json!({"key": key, "repo_path": null, "default": null, "branch": null, "worktree": null,
                         "ahead": null, "merged": null, "pr": null, "state": "proto"}));
    };
    let default = projects::default_branch(&repo);
    let branch = branch_of(&repo, key);
    let ahead = branch.as_deref().and_then(|b| ahead(&repo, &default, b));
    let pr = match (&branch, pr_mode(conn, &t)) {
        (Some(b), true) => pr_lookup(&repo, b),
        _ => None,
    };
    if let Some(pr) = pr.as_ref().filter(|p| p["state"] == "MERGED") {
        if t.phase.as_deref() == Some("ship") && t.status != "done" {
            crate::acp::fights::defeat(ctx, key, &format!("PR #{} merged", pr["number"]))?;
        }
    }
    let state = match (&branch, pr.as_ref().and_then(|p| p["state"].as_str()), ahead) {
        (None, ..) => {
            if t.status == "done" {
                "shipped"
            } else {
                "proto"
            }
        }
        (Some(b), ..) if b.starts_with("proto/") => "proto",
        (_, Some("OPEN"), _) => "pr_open",
        (_, Some("MERGED"), _) => "shipped",
        (_, _, Some(0)) => "leftover",
        _ => "unshipped",
    };
    let worktree = branch.as_deref().and_then(|b| worktree_of(&repo, b));
    Ok(json!({
        "key": key, "repo_path": repo, "default": default, "branch": branch, "worktree": worktree,
        "ahead": ahead, "merged": ahead.map(|a| a == 0), "pr": pr, "state": state,
    }))
}

/// Whether the ticket's project ships by pull request.
fn pr_mode(conn: &Connection, t: &Ticket) -> bool {
    let project = t.project.clone().or_else(|| projects::of_repo(conn, &t.repo).ok().flatten());
    project.and_then(|p| projects::ship_of(conn, &p).ok()).is_some_and(|(mode, _)| mode.as_deref() == Some("pr"))
}

/// `pr_of`, remembered for `PR_TTL_MS` per database and ticket.
fn pr_cached(ctx: &Ctx, key: &str, repo: &str, branch: &str) -> Option<Value> {
    type Seen = HashMap<String, (i64, Option<Value>)>;
    static CACHE: Mutex<Option<Seen>> = Mutex::new(None);
    let id = format!("{}\0{key}", ctx.db_path.display());
    let now = ctx.now();
    let hit = CACHE.lock().ok()?.get_or_insert_default().get(&id).filter(|(at, _)| now - at < PR_TTL_MS).cloned();
    if let Some((_, pr)) = hit {
        return pr;
    }
    let pr = pr_of(repo, branch);
    CACHE.lock().ok()?.get_or_insert_default().insert(id, (now, pr.clone()));
    pr
}

/// For a boss in Ship of a PR project: its PR, after closing and defeating it when the PR has merged. Never fails
/// the caller (fights.list).
pub fn ship_check(ctx: &Ctx, conn: &Connection, key: &str) -> Option<Value> {
    where_is(ctx, conn, key).ok()?.get("pr").cloned().filter(|p| !p.is_null())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::tempdir::Dir;
    use crate::tickets::NewTicket;
    use crate::tmux::Tmux;
    use std::path::{Path, PathBuf};

    pub fn g(dir: &Path, args: &[&str]) {
        let ok = std::process::Command::new("git")
            .args(["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"])
            .args(args)
            .current_dir(dir)
            .output()
            .unwrap()
            .status
            .success();
        assert!(ok, "git {args:?}");
    }

    /// A repo `demo` with one commit on main, registered in `repos`, and a ticket DEM-1 for it.
    pub fn repo(d: &Dir, c: &Ctx) -> (PathBuf, String) {
        let repo = d.path().join("demo");
        std::fs::create_dir_all(&repo).unwrap();
        g(&repo, &["init", "-q", "-b", "main"]);
        g(&repo, &["commit", "-q", "--allow-empty", "-m", "base"]);
        let conn = c.db().unwrap();
        conn.execute("INSERT INTO repos VALUES('demo', ?)", [repo.to_str().unwrap()]).unwrap();
        let key =
            tickets::create(&conn, NewTicket { repo: "demo".into(), title: "t".into(), ..Default::default() }).unwrap();
        (repo, key)
    }

    pub fn ctx(d: &Dir) -> Ctx {
        Ctx::for_test(d.path(), Tmux::private("ship-unit"))
    }

    #[test]
    fn where_follows_a_branch_from_unshipped_to_leftover() {
        let d = Dir::new();
        let c = ctx(&d);
        let (repo, key) = repo(&d, &c);
        let conn = c.db().unwrap();
        let w = where_is(&c, &conn, &key).unwrap();
        assert_eq!(
            (w["state"].as_str(), w["branch"].is_null(), w["default"].as_str()),
            (Some("proto"), true, Some("main"))
        );
        // a prototype branch alone is `proto`; a feature branch wins over it
        g(&repo, &["branch", "proto/dem-1-x"]);
        assert_eq!(where_is(&c, &conn, &key).unwrap()["state"], "proto");
        let wt = d.path().join("demo-dem-1-x");
        g(&repo, &["worktree", "add", "-q", wt.to_str().unwrap(), "-b", "feat/dem-1-x"]);
        g(&wt, &["commit", "-q", "--allow-empty", "-m", "work"]);
        let w = where_is(&c, &conn, &key).unwrap();
        assert_eq!(
            (w["state"].as_str(), w["ahead"].as_i64(), w["merged"].as_bool()),
            (Some("unshipped"), Some(1), Some(false))
        );
        assert_eq!(w["branch"], "feat/dem-1-x");
        assert_eq!(
            std::fs::canonicalize(w["worktree"].as_str().unwrap()).unwrap(),
            std::fs::canonicalize(&wt).unwrap()
        );
        assert!(w["pr"].is_null());
        g(&repo, &["merge", "-q", "--no-ff", "-m", "merge", "feat/dem-1-x"]);
        let w = where_is(&c, &conn, &key).unwrap();
        assert_eq!(
            (w["state"].as_str(), w["ahead"].as_i64(), w["merged"].as_bool()),
            (Some("leftover"), Some(0), Some(true))
        );
        g(&repo, &["worktree", "remove", wt.to_str().unwrap()]);
        g(&repo, &["branch", "-q", "-d", "feat/dem-1-x"]);
        g(&repo, &["branch", "-q", "-D", "proto/dem-1-x"]);
        conn.execute("UPDATE tickets SET status='done'", []).unwrap();
        assert_eq!(where_is(&c, &conn, &key).unwrap()["state"], "shipped");
    }

    #[test]
    fn pr_is_looked_up_only_in_pr_mode_and_a_merged_one_closes_a_ticket_in_ship() {
        let d = Dir::new();
        let c = ctx(&d);
        let (repo, key) = repo(&d, &c);
        let conn = c.db().unwrap();
        g(&repo, &["branch", "feat/dem-1-x"]);
        let open = |_: &str, _: &str| Some(json!({"number": 7, "state": "OPEN"}));
        let merged = |_: &str, _: &str| Some(json!({"number": 7, "state": "MERGED"}));
        // local mode never asks
        let w = where_with(&c, &conn, &key, open).unwrap();
        assert!(w["pr"].is_null() && w["state"] == "leftover");
        tickets::update(
            &conn,
            &key,
            json!({"project": "P", "status": "doing", "phase": "ship"}).as_object().unwrap(),
            None,
        )
        .unwrap();
        projects::set_ship(&conn, "P", Some("pr"), None).unwrap();
        let w = where_with(&c, &conn, &key, open).unwrap();
        assert_eq!((w["state"].as_str(), w["pr"]["number"].as_i64()), (Some("pr_open"), Some(7)));
        assert_eq!(tickets::get(&conn, &key).unwrap().status, "doing");
        // merged: shipped, the ticket closes and pays its item XP once
        let w = where_with(&c, &conn, &key, merged).unwrap();
        assert_eq!(w["state"], "shipped");
        assert_eq!(tickets::get(&conn, &key).unwrap().status, "done");
        assert_eq!(crate::xp::total(&conn).unwrap(), crate::score::ITEM_XP);
        where_with(&c, &conn, &key, merged).unwrap();
        assert_eq!(crate::db::rows(&conn, "SELECT 1 FROM xp WHERE kind='item'", []).unwrap().len(), 1);
        // the repo has no remote, so the real lookup finds no PR
        assert!(where_is(&c, &conn, &key).unwrap()["pr"].is_null());
    }
}
