//! Where a ticket's work is in git: its branch and worktree, how far ahead of the default branch it is, and, for a
//! project that ships by pull request, the PR.
use crate::ctx::Ctx;
use crate::projects;
use crate::tickets::{self, Ticket};
use crate::tools::key_in_branch;
use crate::util::git;
use crate::util::{Conflict, NotFound};
use anyhow::{bail, Result};
use rusqlite::Connection;
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap};
use std::sync::Mutex;

/// A PR lookup is a network call: a ticket's is repeated at most this often (ms) while the app polls fights.
const PR_TTL_MS: i64 = 30_000;

/// Local branch names of a repo.
fn branches(repo: &str) -> Vec<String> {
    git(repo, &["for-each-ref", "--format=%(refname:short)", "refs/heads"]).lines().map(String::from).collect()
}

/// The worktrees of a repo as (path, branch); the first is the main checkout. A detached one has no branch.
fn worktrees(repo: &str) -> Vec<(String, Option<String>)> {
    let list = git(repo, &["worktree", "list", "--porcelain"]);
    let field = |b: &str, k: &str| b.lines().find_map(|l| l.strip_prefix(k)).map(String::from);
    list.split("\n\n").filter_map(|b| Some((field(b, "worktree ")?, field(b, "branch refs/heads/")))).collect()
}

/// The worktree a branch is checked out in.
fn worktree_of(repo: &str, branch: &str) -> Option<String> {
    worktrees(repo).into_iter().find(|(_, b)| b.as_deref() == Some(branch)).map(|(p, _)| p)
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

/// Runs git and fails with its message.
fn run_git(repo: &str, args: &[&str]) -> Result<()> {
    let o = std::process::Command::new("git").args(args).current_dir(repo).output()?;
    if !o.status.success() {
        bail!("git {}: {}", args.join(" "), String::from_utf8_lossy(&o.stderr).trim());
    }
    Ok(())
}

/// `3d`, `5h` or `12m`: how long ago a commit was made.
fn age(ctx: &Ctx, repo: &str, branch: &str) -> String {
    let at: i64 = git(repo, &["log", "-1", "--format=%ct", branch]).parse().unwrap_or(0);
    let mins = ((ctx.now() / 1000 - at) / 60).max(0);
    match mins {
        0..=59 => format!("{mins}m"),
        60..=2879 => format!("{}h", mins / 60),
        _ => format!("{}d", mins / 1440),
    }
}

/// The work lying around: `unmerged` (branches or worktrees with commits the default branch lacks, or with
/// uncommitted changes), `merged` (merged but never removed) and `doing` (tickets in doing that no Claude session is
/// running). Covers the repos of one project, or of every project with a repo. Read only.
pub fn loose_ends(ctx: &Ctx, conn: &Connection, project: Option<&str>) -> Result<Value> {
    let names: Vec<String> = match project {
        Some(p) => vec![p.to_string()],
        None => crate::db::rows(conn, "SELECT name FROM projects ORDER BY name", [])?
            .iter()
            .filter_map(|r| r["name"].as_str().map(String::from))
            .collect(),
    };
    let mut repos: BTreeMap<String, (String, String)> = BTreeMap::new(); // path -> (repo, project)
    for p in &names {
        let repo = projects::main_repo(conn, p)?;
        if let Some((repo, path)) = repo.and_then(|r| tickets::repo_path(conn, &r).ok().flatten().map(|path| (r, path)))
        {
            repos.entry(path).or_insert((repo, p.clone()));
        }
    }
    let (mut unmerged, mut merged) = (vec![], vec![]);
    for (path, (repo, project)) in &repos {
        let default = projects::default_branch(path);
        let trees = worktrees(path);
        let mut found: Vec<(String, Option<String>)> = trees
            .iter()
            .skip(1) // the main checkout is not loose
            .filter_map(|(p, b)| Some((b.clone()?, Some(p.clone()))))
            .collect();
        for b in branches(path) {
            if !trees.iter().any(|(_, tb)| tb.as_deref() == Some(&b)) {
                found.push((b, None));
            }
        }
        for (branch, worktree) in found.into_iter().filter(|(b, _)| b != &default) {
            let ahead = ahead(path, &default, &branch).unwrap_or(0);
            let dirty = worktree.as_deref().is_some_and(|w| !git(w, &["status", "--porcelain"]).is_empty());
            let key = key_in_branch(&branch);
            let ticket_project =
                key.as_deref().and_then(|k| tickets::find(conn, k).ok().flatten()).and_then(|t| t.project);
            let row = json!({
                "repo": repo, "repo_path": path, "branch": branch, "worktree": worktree, "ahead": ahead, "dirty": dirty,
                "age": age(ctx, path, &branch), "key": key, "project": ticket_project.unwrap_or_else(|| project.clone()),
            });
            if ahead > 0 || dirty { &mut unmerged } else { &mut merged }.push(row);
        }
    }
    let mut doing = vec![];
    for t in tickets::list(conn, project)?.into_iter().filter(|t| t.status == "doing") {
        if crate::sessions::ticket_hook_live(conn, &t.key)?.is_none() && !crate::acp::is_live(conn, &t.key) {
            doing.push(json!({"key": t.key, "title": t.title, "session": t.session, "since": t.updated}));
        }
    }
    Ok(json!({"scanned": crate::util::iso_from_ms(ctx.now()), "unmerged": unmerged, "merged": merged, "doing": doing}))
}

/// Removes a branch and its worktree. `repo_path` must be a known repo and `branch` not its default branch. Without
/// `force`, a branch with commits the default branch lacks, or a worktree with changes, is refused.
pub fn clean(conn: &Connection, repo_path: &str, branch: &str, force: bool) -> Result<Value> {
    let known: bool = conn.query_row("SELECT EXISTS(SELECT 1 FROM repos WHERE path=?)", [repo_path], |r| r.get(0))?;
    if !known {
        bail!("{repo_path} is not a known repo");
    }
    let default = projects::default_branch(repo_path);
    if branch == default {
        bail!("{branch} is the default branch");
    }
    if !branches(repo_path).iter().any(|b| b == branch) {
        return Err(NotFound(format!("no branch {branch} in {repo_path}")).into());
    }
    let n = ahead(repo_path, &default, branch).unwrap_or(0);
    if n > 0 && !force {
        bail!(Conflict(format!("{branch} has {n} commit(s) that {default} lacks; clean with force to drop them")));
    }
    let worktree = worktree_of(repo_path, branch);
    if let Some(w) = &worktree {
        run_git(
            repo_path,
            &["worktree", "remove", w, "--force"]
                .iter()
                .copied()
                .filter(|a| force || *a != "--force")
                .collect::<Vec<_>>(),
        )?;
    }
    run_git(repo_path, &["branch", if force { "-D" } else { "-d" }, branch])?;
    Ok(json!({"removed": {"worktree": worktree, "branch": branch}}))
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

    #[test]
    fn loose_ends_list_unmerged_then_merged_worktrees_and_doing_tickets_without_a_session() {
        let d = Dir::new();
        let c = ctx(&d);
        let (repo, key) = repo(&d, &c);
        let conn = c.db().unwrap();
        projects::create(&conn, "P", Some("demo")).unwrap();
        let wt = d.path().join("demo-dem-1-x");
        g(&repo, &["worktree", "add", "-q", wt.to_str().unwrap(), "-b", "feat/dem-1-x"]);
        g(&wt, &["commit", "-q", "--allow-empty", "-m", "work"]);
        g(&repo, &["branch", "stray"]); // a branch alone, nothing on it
        let v = loose_ends(&c, &conn, None).unwrap();
        let rows = |v: &Value, k: &str| v[k].as_array().unwrap().clone();
        let u = rows(&v, "unmerged");
        assert_eq!(u.len(), 1, "{v}");
        assert_eq!(
            (u[0]["branch"].as_str(), u[0]["ahead"].as_i64(), u[0]["dirty"].as_bool()),
            (Some("feat/dem-1-x"), Some(1), Some(false))
        );
        assert_eq!(
            (u[0]["key"].as_str(), u[0]["project"].as_str(), u[0]["repo"].as_str()),
            (Some("DEM-1"), Some("P"), Some("demo"))
        );
        assert!(u[0]["worktree"].is_string() && u[0]["age"].is_string() && u[0]["repo_path"].is_string());
        let m = rows(&v, "merged");
        assert_eq!(m.len(), 1, "the main checkout and the default branch are not loose: {v}");
        assert_eq!((m[0]["branch"].as_str(), m[0]["worktree"].is_null()), (Some("stray"), true));
        // merged: it moves over; uncommitted work in a merged worktree stays unmerged
        g(&repo, &["merge", "-q", "--no-ff", "-m", "merge", "feat/dem-1-x"]);
        let v = loose_ends(&c, &conn, Some("P")).unwrap();
        assert_eq!((rows(&v, "unmerged").len(), rows(&v, "merged").len()), (0, 2));
        std::fs::write(wt.join("scratch"), "x").unwrap();
        let v = loose_ends(&c, &conn, Some("P")).unwrap();
        assert_eq!((rows(&v, "unmerged")[0]["dirty"].as_bool(), rows(&v, "merged").len()), (Some(true), 1));
        assert!(loose_ends(&c, &conn, Some("other")).unwrap()["merged"].as_array().unwrap().is_empty());
        // doing: only without a live session
        conn.execute("UPDATE tickets SET status='doing', session='s1'", []).unwrap();
        conn.execute("INSERT INTO sessions(id,repo,cwd,state) VALUES('s1','demo','/tmp','working')", []).unwrap();
        assert!(rows(&loose_ends(&c, &conn, None).unwrap(), "doing").is_empty());
        conn.execute("UPDATE sessions SET ended='2026-12-02T10:00:00.000Z', state='ended'", []).unwrap();
        let doing = rows(&loose_ends(&c, &conn, None).unwrap(), "doing");
        assert_eq!(
            (doing[0]["key"].as_str(), doing[0]["session"].as_str(), doing[0]["title"].as_str()),
            (Some(key.as_str()), Some("s1"), Some("t"))
        );
        conn.execute("INSERT INTO acp_sessions(key,cwd,kind,started) VALUES(?,'/tmp','claude','x')", [&key]).unwrap();
        assert!(rows(&loose_ends(&c, &conn, None).unwrap(), "doing").is_empty(), "a live ACP session counts");
    }

    #[test]
    fn clean_refuses_unmerged_work_and_the_default_branch_unless_forced() {
        let d = Dir::new();
        let c = ctx(&d);
        let (repo, _) = repo(&d, &c);
        let conn = c.db().unwrap();
        let rp = repo.to_str().unwrap();
        let wt = d.path().join("wt");
        g(&repo, &["worktree", "add", "-q", wt.to_str().unwrap(), "-b", "feat/dem-1-x"]);
        g(&wt, &["commit", "-q", "--allow-empty", "-m", "work"]);
        let err = |r: Result<Value>| r.unwrap_err().to_string();
        assert!(err(clean(&conn, rp, "main", true)).contains("default branch"));
        assert!(err(clean(&conn, "/elsewhere", "feat/dem-1-x", true)).contains("not a known repo"));
        assert!(err(clean(&conn, rp, "nope", true)).contains("no branch"));
        assert!(err(clean(&conn, rp, "feat/dem-1-x", false)).contains("1 commit"));
        assert!(wt.exists() && branches(rp).contains(&"feat/dem-1-x".to_string()), "nothing was touched");
        let v = clean(&conn, rp, "feat/dem-1-x", true).unwrap();
        assert_eq!(v["removed"]["branch"], "feat/dem-1-x");
        assert!(
            v["removed"]["worktree"].is_string() && !wt.exists() && !branches(rp).contains(&"feat/dem-1-x".to_string())
        );
        // merged work goes without force; a worktree with changes does not
        let wt = d.path().join("wt2");
        g(&repo, &["worktree", "add", "-q", wt.to_str().unwrap(), "-b", "done"]);
        std::fs::write(wt.join("scratch"), "x").unwrap();
        assert!(clean(&conn, rp, "done", false).is_err() && wt.exists());
        std::fs::remove_file(wt.join("scratch")).unwrap();
        assert_eq!(clean(&conn, rp, "done", false).unwrap()["removed"]["branch"], "done");
        g(&repo, &["branch", "bare"]);
        assert!(clean(&conn, rp, "bare", false).unwrap()["removed"]["worktree"].is_null());
    }
}
