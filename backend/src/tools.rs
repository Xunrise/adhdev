//! The tool registry: every adhd capability as a named tool with a description and params.
//! One table serves HTTP (`/api/tools`), the CLI (`adhd tool NAME '{json}'`) and, later, MCP.
use crate::acp;
use crate::ctx::Ctx;
use crate::panes::{self, Sel};
use crate::projects::{self, Service};
use crate::tickets::{self, NewTicket, Ticket};
use crate::{connections, focus, items, notes, palaver, review, settings, summary};
use anyhow::{anyhow, bail, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Map, Value};

pub struct Tool {
    pub name: &'static str,
    pub desc: &'static str,
    pub params: &'static [(&'static str, &'static str)],
    pub run: fn(&Ctx, Value) -> Result<Value>,
}

const PANE_KEY: (&str, &str) = ("key", "ticket key (or caller_pane)");

pub const TOOLS: &[Tool] = &[
    Tool { name: "settings.get", desc: "All adhd settings with their values, defaults and descriptions", params: &[], run: |c, _| settings::all(&c.db()?).map(Value::Array) },
    Tool {
        name: "settings.set",
        desc: "Change an ADHDev setting (null resets it to the default)",
        params: &[("key", "setting key"), ("value", "new value (same type as the default)")],
        run: |c, a| {
            let key = str_arg(&a, "key")?;
            let value = settings::set(&c.db()?, &key, &a["value"])?;
            Ok(json!({"key": key, "value": value}))
        },
    },
    Tool { name: "connections.status", desc: "Status of the tools ADHDev talks to", params: &[], run: |c, _| Ok(connections::status(c)) },
    Tool { name: "adhd.summary", desc: "What needs attention, what is being worked on, ready tickets, projects, focus and calls", params: &[], run: |c, _| summary::summary(c) },
    Tool { name: "project.list", desc: "ADHDev projects: Palaver link, home repo and its path, default branch, ship mode and after-ship command", params: &[], run: |c, _| projects::list(&c.db()?).map(Value::Array) },
    Tool {
        name: "project.overview",
        desc: "A project: planned tickets by cluster, in progress, recently done, live sessions",
        params: &[("project", "project name")],
        run: |c, a| {
            let conn = c.db()?;
            projects::overview(&conn, &str_arg(&a, "project")?, &summary::live_sessions(c, &conn)?)
        },
    },
    Tool {
        name: "project.link_palaver",
        desc: "Link an ADHDev project to a Palaver project",
        params: &[("project", "ADHDev project"), ("palaver", "Palaver project name")],
        run: |c, a| {
            let (project, pv) = (str_arg(&a, "project")?, str_arg(&a, "palaver")?);
            projects::link_palaver(&c.db()?, &project, &pv)?;
            Ok(json!({"project": project, "palaver": pv}))
        },
    },
    Tool {
        name: "project.set_services",
        desc: "Set a project's default panes, e.g. [{name:'backend', cmd:'npm run api', cwd:'server'}]",
        params: &[("project", "project name"), ("services", "list of {name, cmd, cwd?}")],
        run: |c, a| {
            let project = str_arg(&a, "project")?;
            let services: Vec<Service> = serde_json::from_value(a["services"].clone()).map_err(|e| anyhow!("services must be a list of {{name, cmd, cwd?}}: {e}"))?;
            projects::set_services(&c.db()?, &project, &services)?;
            Ok(json!({"project": project, "services": services}))
        },
    },
    Tool {
        name: "project.set_ship",
        desc: "How a project ships: ship_mode local (merge into the default branch; the default) or pr (open a PR, ADHDev closes the ticket when it merges), null resets it. after_ship is a command run on the default branch after a local ship (empty clears it)",
        params: &[("project", "project name"), ("ship_mode", "local | pr | null"), ("after_ship", "optional command, e.g. ./install.sh")],
        run: |c, a| {
            let conn = c.db()?;
            let project = str_arg(&a, "project")?;
            let mode = opt_str(&a, "ship_mode");
            let after = opt_str(&a, "after_ship");
            projects::set_ship(&conn, &project, mode.as_deref(), after.as_deref())?;
            let repo_path = projects::main_repo(&conn, &project)?.and_then(|r| tickets::repo_path(&conn, &r).ok().flatten());
            let default_branch = repo_path.as_deref().map(projects::default_branch);
            Ok(json!({"project": project, "ship_mode": mode, "after_ship": after, "repo_path": repo_path, "default_branch": default_branch}))
        },
    },
    Tool {
        name: "project.loose_ends",
        desc: "Work lying around in a project's repos (every project's without `project`): unmerged and merged-but-not-removed branches and worktrees, and doing tickets without a running Claude session. Read only",
        params: &[("project", "optional project name")],
        run: |c, a| crate::ship::loose_ends(c, &c.db()?, opt_str(&a, "project").as_deref()),
    },
    Tool {
        name: "project.clean",
        desc: "Remove a branch and its worktree from a known repo (never the default branch). Refused for commits the default branch lacks, or changes in the worktree, unless force",
        params: &[("repo_path", "repo path, as in project.loose_ends"), ("branch", "branch name"), ("force", "optional: true to drop unmerged work")],
        run: |c, a| crate::ship::clean(&c.db()?, &str_arg(&a, "repo_path")?, &str_arg(&a, "branch")?, a["force"].as_bool().unwrap_or(false)),
    },
    Tool {
        name: "project.housekeep",
        desc: "Start a Claude session that tidies a project's planned tickets: duplicates, clusters, titles, stale items",
        params: &[("project", "project name")],
        run: |c, a| {
            let conn = c.db()?;
            let project = str_arg(&a, "project")?;
            let repo = projects::main_repo(&conn, &project)?.ok_or_else(|| anyhow!("project {project} has no tickets"))?;
            let tk = format!("{} tool", c.exe);
            let prompt = format!(
                "Housekeeping for ADHDev project \"{project}\". Do not implement anything. Read the project with: {tk} project.overview '{{\"project\":\"{project}\"}}'. Then tidy its planned (todo/backlog) tickets: merge duplicates (cancel the duplicate with {tk} ticket.update '{{\"key\":\"…\",\"status\":\"canceled\"}}' and fold its details into the kept one), group them into a few clear clusters ({tk} ticket.update '{{\"key\":\"…\",\"cluster\":\"…\"}}'), sharpen vague titles, and set priority 1-4 where obvious. Use the done tickets as context for what is already built. Finish with a short list of what you changed and any ticket you think should be dropped (ask before dropping)."
            );
            let name = format!("{}-housekeeping", project.chars().filter(|ch| ch.is_alphanumeric() || *ch == '_' || *ch == '-').collect::<String>());
            Ok(json!({"window": panes::run_claude(&conn, &c.tmux, &repo, &name, &prompt)?}))
        },
    },
    Tool { name: "ticket.get", desc: "A ticket with its links and sessions", params: &[("key", "ticket key")], run: |c, a| ticket_view(c, &c.db()?, &tickets::get(&c.db()?, &str_arg(&a, "key")?)?) },
    Tool {
        name: "ticket.add",
        desc: "Add a planned ticket to a project (for later or parallel work); a project that does not exist yet is created",
        params: &[
            ("project", "project name"),
            ("title", "short title"),
            ("body", "optional details"),
            ("cluster", "optional cluster"),
            ("repo", "optional repo; defaults to the caller session repo, the caller pane's session repo or the project main repo"),
            ("session", "optional calling session id"),
        ],
        run: |c, a| {
            let conn = c.db()?;
            let project = str_arg(&a, "project")?.trim().to_string();
            let session = opt_str(&a, "session");
            let repo = caller_repo(&conn, &a)
                .or_else(|| projects::main_repo(&conn, &project).ok().flatten())
                .ok_or_else(|| anyhow!("no repo: pass \"repo\""))?;
            let title = str_arg(&a, "title")?;
            let tx = conn.unchecked_transaction()?;
            let new_project = !projects::exists(&tx, &project)?;
            if new_project {
                projects::create(&tx, &project, Some(&repo))?;
            }
            let key = tickets::create(
                &tx,
                NewTicket { repo, title: title.clone(), body: opt_str(&a, "body").unwrap_or_default(), project: Some(project.clone()), cluster: opt_str(&a, "cluster"), ..Default::default() },
            )?;
            if let Some(s) = &session {
                tickets::event(&tx, &key, Some(s), "comment", "added from a Claude session")?;
            }
            tx.commit()?;
            Ok(json!({"key": key, "project": project, "title": title, "new_project": new_project}))
        },
    },
    Tool {
        name: "ticket.list",
        desc: "All tickets, or those of one project, by rank",
        params: &[("project", "optional project name")],
        run: |c, a| Ok(serde_json::to_value(tickets::list(&c.db()?, opt_str(&a, "project").as_deref())?)?),
    },
    Tool {
        name: "ticket.recent",
        desc: "Open tickets, newest activity first (updates, events, sessions); `limit` defaults to 20",
        params: &[("limit", "optional maximum")],
        run: |c, a| {
            let limit = a.get("limit").and_then(Value::as_u64).unwrap_or(20) as usize;
            Ok(serde_json::to_value(tickets::recent(&c.db()?, limit)?)?)
        },
    },
    Tool {
        name: "ticket.update",
        desc: "Change tickets: title, body, status (backlog|todo|doing|done|canceled), priority, cluster, project, phase (proto|spec|plan|build|ship; null leaves the workflow), ready and confirmed (true|false: set ready when you stop at a gate; a phase change clears both unless you set them). A forward phase move pays XP once. `keys` changes several at once, all or none",
        params: &[("key", "ticket key (or keys: list of keys)"), ("...", "fields to change")],
        run: |c, a| {
            let keys = keys_arg(&a)?;
            let mut fields = a.as_object().cloned().unwrap_or_default();
            for k in ["key", "keys", "caller_pane"] {
                fields.remove(k);
            }
            let conn = c.db()?;
            let tx = conn.unchecked_transaction()?;
            let out = keys.iter().map(|k| tickets::update(&tx, k, &fields, None)).collect::<Result<Vec<Ticket>>>()?;
            tx.commit()?;
            Ok(if a.get("keys").is_some() { serde_json::to_value(out)? } else { serde_json::to_value(&out[0])? })
        },
    },
    Tool {
        name: "ticket.set_project",
        desc: "Assign tickets to an ADHDev project (created if new)",
        params: &[("key", "ticket key (or keys: list of keys)"), ("project", "project name")],
        run: |c, a| {
            let (keys, project) = (keys_arg(&a)?, str_arg(&a, "project")?);
            let fields = json!({"project": project}).as_object().cloned().unwrap_or_default();
            let conn = c.db()?;
            let tx = conn.unchecked_transaction()?;
            // a ticket without a repo gets the project's, and a session it has restarts there
            let repo = projects::main_repo(&tx, &project)?;
            let mut moved = vec![];
            for k in &keys {
                tickets::update(&tx, k, &fields, None)?;
                if let (Some(repo), true) = (&repo, tickets::get(&tx, k)?.repo.is_empty()) {
                    tx.execute("UPDATE tickets SET repo=? WHERE key=?", params![repo, k])?;
                    moved.push(k);
                }
            }
            tx.commit()?;
            for k in moved {
                if conn.query_row("SELECT 1 FROM acp_sessions WHERE key=?", [k], |_| Ok(())).optional()?.is_some() {
                    acp::fights::relaunch(c, k, &project)?;
                }
            }
            Ok(json!({"keys": keys, "project": project}))
        },
    },
    Tool {
        name: "ticket.delete",
        desc: "Delete tickets with their activity and links (not while in a fight); all or none",
        params: &[("key", "ticket key (or keys: list of keys)")],
        run: |c, a| {
            let keys = keys_arg(&a)?;
            let conn = c.db()?;
            let tx = conn.unchecked_transaction()?;
            for k in &keys {
                tickets::delete(&tx, k)?;
            }
            tx.commit()?;
            Ok(json!({"deleted": keys}))
        },
    },
    Tool {
        name: "project.create",
        desc: "Create an empty project",
        params: &[("project", "project name"), ("repo", "optional home repo for its tickets; defaults to the caller session's repo")],
        run: |c, a| {
            let conn = c.db()?;
            let repo = caller_repo(&conn, &a);
            Ok(json!({"project": projects::create(&conn, &str_arg(&a, "project")?, repo.as_deref())?, "repo": repo}))
        },
    },
    Tool {
        name: "project.rename",
        desc: "Rename a project; its tickets follow. Refuses a name that is taken",
        params: &[("project", "current name"), ("to", "new name")],
        run: |c, a| Ok(json!({"project": projects::rename(&c.db()?, &str_arg(&a, "project")?, &str_arg(&a, "to")?)?})),
    },
    Tool {
        name: "project.delete",
        desc: "Delete a project; its tickets stay, without a project",
        params: &[("project", "project name")],
        run: |c, a| {
            let p = str_arg(&a, "project")?;
            Ok(json!({"project": p, "unassigned": projects::delete(&c.db()?, &p)?}))
        },
    },
    Tool { name: "ticket.links", desc: "Context linked to a ticket", params: &[("key", "ticket key")], run: |c, a| tickets::links(&c.db()?, &str_arg(&a, "key")?).map(Value::Array) },
    Tool {
        name: "ticket.comment",
        desc: "Add a comment to a ticket's activity log",
        params: &[("key", "ticket key"), ("text", "the comment")],
        run: |c, a| {
            let (conn, key) = (c.db()?, str_arg(&a, "key")?);
            tickets::get(&conn, &key)?;
            tickets::event(&conn, &key, None, "comment", &str_arg(&a, "text")?)?;
            ticket_view(c, &conn, &tickets::get(&conn, &key)?)
        },
    },
    Tool {
        name: "ticket.close",
        desc: "Close a ticket with an optional summary; earns item XP",
        params: &[("key", "ticket key"), ("summary", "optional: what was done")],
        run: |c, a| {
            let (conn, key) = (c.db()?, str_arg(&a, "key")?);
            let tx = conn.unchecked_transaction()?;
            tickets::close(&tx, &key, None, &opt_str(&a, "summary").unwrap_or_default())?;
            tx.commit()?;
            ticket_view(c, &conn, &tickets::get(&conn, &key)?)
        },
    },
    Tool {
        name: "fight.join",
        desc: "Put a ticket into a fight (a new one unless `fight` names an open one) and into doing; it starts a Claude session seeded with the ticket (and the focus items, if any) unless agent is false. Needs the daemon",
        params: &[("key", "ticket key"), ("fight", "optional: id of an open fight to join"), ("agent", "optional: false for a solo boss without a Claude session (default true)"), ("focus", "optional: list of strings, what this round should go after; appended to the seed prompt")],
        run: |c, a| {
            let agent = match a.get("agent") {
                None | Some(Value::Null) => true,
                Some(v) => v.as_bool().ok_or_else(|| anyhow!("agent must be true or false"))?,
            };
            let focus = match a.get("focus") {
                None | Some(Value::Null) => vec![],
                Some(v) => v
                    .as_array()
                    .and_then(|l| l.iter().map(|f| f.as_str().map(String::from)).collect())
                    .ok_or_else(|| anyhow!("focus must be a list of strings"))?,
            };
            acp::fights::join(c, &str_arg(&a, "key")?, opt_int(&a, "fight")?, agent, acp::StartArgs { focus, ..Default::default() })
        },
    },
    Tool {
        name: "task.start",
        desc: "Start a task from a prompt: files a ticket (in `project`, else in Inbox with no repo, where Claude picks the project) and sends a new Claude boss into a new fight with it. Returns {key, fight}. Needs the daemon",
        params: &[("prompt", "what to do"), ("project", "optional project name; it needs a repo")],
        run: |c, a| {
            let prompt = str_arg(&a, "prompt")?;
            acp::fights::start_task(c, &prompt, opt_str(&a, "project").as_deref())
        },
    },
    Tool {
        name: "session.branch",
        desc: "Branch a Claude session at one of its turns: files a child ticket in the same project and starts a Claude session that carries the parent's turns up to `turn`. Returns {key, fight}. Needs the daemon",
        params: &[("key", "ticket key of the session to branch"), ("turn", "id of the turn to branch from (a route node's `turn`)")],
        run: |c, a| acp::fights::branch(c, &str_arg(&a, "key")?, int_arg(&a, "turn")?),
    },
    Tool {
        name: "fight.flee",
        desc: "Leave the fight: stops the ticket's Claude session and moves the ticket to canceled, todo or backlog",
        params: &[("key", "ticket key"), ("status", "canceled | todo | backlog")],
        run: |c, a| acp::fights::flee(c, &str_arg(&a, "key")?, &str_arg(&a, "status")?),
    },
    Tool {
        name: "fight.defeat",
        desc: "Defeat the boss: closes the ticket (earns item XP), removes it from its fight and stops its Claude session",
        params: &[("key", "ticket key"), ("summary", "optional: what was done")],
        run: |c, a| acp::fights::defeat(c, &str_arg(&a, "key")?, &opt_str(&a, "summary").unwrap_or_else(|| "defeated in focus mode".into())),
    },
    Tool {
        name: "project.set_account",
        desc: "File a project under an account (client) for the dashboard; an empty account clears it",
        params: &[("project", "ADHDev project"), ("account", "account name, created when new; empty clears")],
        run: |c, a| {
            let (p, acc) = (str_arg(&a, "project")?, a["account"].as_str().ok_or_else(|| anyhow!("account required"))?.to_string());
            projects::set_account(&c.db()?, &p, &acc)?;
            Ok(json!({"project": p, "account": Some(acc.trim()).filter(|a| !a.is_empty())}))
        },
    },
    Tool {
        name: "account.update",
        desc: "Change settings of an account (client); null clears a field. Fields: display_name, color (account palette), kind employer|client|personal, status active|paused|closed, description, contacts, palaver, notion_client, jira_mode ingest|daemon|off, jira_site, due_edits write_back|override|local_only, archive_days 1|7|30, default_repo",
        params: &[("account", "account name"), ("…fields", "the settings to change, as top-level fields")],
        run: |c, a| {
            let (conn, name) = (c.db()?, str_arg(&a, "account")?);
            projects::update_account(&conn, &name, &fields_arg(&a, &["account"]))?;
            Ok(json!({"account": name}))
        },
    },
    Tool {
        name: "board_project.update",
        desc: "Change settings of a board project (created on first write); null = inherit from the account. Fields: description, status, start, end_date (YYYY-MM-DD), tags, contacts, palaver, notion_project, repo, jira_mode, jql, due_edits, archive_days, import_target. `account_fields` are account settings written in the same transaction",
        params: &[("account", "account name"), ("project", "board project name"), ("…fields", "the settings to change, as top-level fields"), ("account_fields", "optional object of account settings")],
        run: |c, a| {
            let (conn, acc, p) = (c.db()?, str_arg(&a, "account")?, str_arg(&a, "project")?);
            let af = match &a["account_fields"] {
                Value::Null => None,
                Value::Object(m) => Some(m),
                _ => bail!("account_fields must be an object"),
            };
            projects::update_board_project(&conn, &acc, &p, &fields_arg(&a, &["account", "project", "account_fields"]), af)?;
            Ok(json!({"account": acc, "project": p}))
        },
    },
    Tool {
        name: "focus.start",
        desc: "Start a focus (or break) block; a block already running is superseded. Returns the block with remaining_s",
        params: &[("planned_min", "minutes, 1-1440"), ("kind", "focus (default) or break"), ("ref", "optional item ref the block is for")],
        run: |c, a| {
            let kind = opt_str(&a, "kind").unwrap_or_else(|| "focus".into());
            focus::start(&c.db()?, c.now(), &kind, int_arg(&a, "planned_min")?, opt_str(&a, "ref").as_deref())
        },
    },
    Tool {
        name: "focus.adjust",
        desc: "Change the planned minutes of the running block (at least 1). Returns the block",
        params: &[("planned_min", "minutes, 1-1440")],
        run: |c, a| focus::adjust(&c.db()?, c.now(), int_arg(&a, "planned_min")?),
    },
    Tool {
        name: "focus.stop",
        desc: "End the running block as completed (default) or abandoned. A running round is finished with the same outcome. Returns {outcome, xp, break_min (minutes of break on offer after a completed focus block), round}",
        params: &[("outcome", "completed (default) or abandoned")],
        run: |c, a| focus::stop(&c.db()?, c.now(), &opt_str(&a, "outcome").unwrap_or_else(|| "completed".into())),
    },
    Tool {
        name: "focus.review",
        desc: "Digest of a focus block's window across sessions: duration, per-session legs and counts (shipped, unasked, found), evidence gained by pinned notes, XP. Defaults to the latest focus block",
        params: &[("block", "optional block id")],
        run: |c, a| review::digest(&c.db()?, opt_int(&a, "block")?, c.now()),
    },
    Tool {
        name: "round.start",
        desc: "Start a round: a focus block fought against a lineup of bosses (supersedes a running block). Returns the round with its block, meter and tier",
        params: &[
            ("planned_min", "minutes, 1-1440"),
            ("lineup", "array of ticket keys or {key, solo?, objectives?}"),
            ("fight", "optional fight id"),
            ("ref", "optional item ref"),
        ],
        run: |c, a| {
            let lineup = focus::parse_lineup(&a["lineup"])?;
            focus::start_round(&c.db()?, c.now(), int_arg(&a, "planned_min")?, &lineup, opt_int(&a, "fight")?, opt_str(&a, "ref").as_deref())
        },
    },
    Tool {
        name: "round.read",
        desc: "Credit reading time to the running round (the app knows when you really read). Returns {credited}; false when no round runs",
        params: &[("seconds", "credited seconds, > 0")],
        run: |c, a| {
            let s = num(&a, "seconds", 0.0)?;
            let credited = focus::signal(&c.db()?, c.now(), "read", None, Some(&s.to_string()))?;
            Ok(json!({"credited": credited}))
        },
    },
    Tool {
        name: "round.finish",
        desc: "Finish the running round as completed or abandoned; the daemon computes the XP from the recorded signals. Returns {id, outcome, xp, break_min, round: {xp, breakdown}}",
        params: &[("outcome", "completed or abandoned")],
        run: |c, a| focus::finish(&c.db()?, c.now(), &str_arg(&a, "outcome")?),
    },
    Tool {
        name: "round.prep",
        desc: "Record prep work (it is banked into the next round). Returns {xp, pending}",
        params: &[
            ("minutes", "active prep minutes (counts up to 10)"),
            ("subtasks", "accepted subtasks"),
            ("groomed", "groomed tickets"),
            ("chained", "quests chained into an adventure"),
        ],
        run: |c, a| {
            focus::prep(&c.db()?, c.now(), num(&a, "minutes", 0.0)?, opt_int(&a, "subtasks")?.unwrap_or(0), opt_int(&a, "groomed")?.unwrap_or(0), opt_int(&a, "chained")?.unwrap_or(0))
        },
    },
    Tool {
        name: "quest.start",
        desc: "Start (or reuse) the quest giver session of a project; without a project it runs in the home directory. Returns the session view. Needs the daemon",
        params: &[("project", "optional project name"), ("minutes", "optional round length the quests are sized for (default 25)")],
        run: |c, a| crate::quest::start(c, opt_str(&a, "project").as_deref(), if a["minutes"].is_null() { None } else { Some(num(&a, "minutes", 25.0)?) }),
    },
    Tool {
        name: "quest.accept",
        desc: "Accept a quest offer in one transaction: a keyed quest (KEY-1) grooms that ticket (why and `- [ ]` subtasks appended), an unkeyed one creates a ticket in `project`. Returns {key, created, objectives, prep}",
        params: &[("offer", "the quest offer {title, why, objectives[], key?}; its fields may also be passed at the top level"), ("project", "project for a new ticket")],
        run: |c, a| crate::quest::accept_quest(c, &a),
    },
    Tool {
        name: "adventure.accept",
        desc: "Accept an adventure offer in one transaction: a parent ticket (keyed grooms, else new \"Adventure: title\") and one ticket per quest, each blocked by the previous. Returns {parent, keys, first, prep}",
        params: &[("offer", "the adventure offer {title, goal, key?, quests[{title, why, objectives[], key?}]}; fields may also be top level"), ("project", "project for new tickets")],
        run: |c, a| crate::quest::accept_adventure(c, &a),
    },
    Tool {
        name: "item.done",
        desc: "Finish an item (adhd:KEY or source:ext_id); a mirrored item closes its ticket. Returns the XP earned",
        params: &[("ref", "item ref, e.g. adhd:DEM-1 or secretary:abc")],
        run: |c, a| {
            let r = str_arg(&a, "ref")?;
            let earned = items::done(&c.db()?, c.now(), &r)?;
            Ok(json!({"ref": r, "earned": earned}))
        },
    },
    Tool {
        name: "item.undo",
        desc: "Undo a finished item; takes its XP back and reopens a mirrored ticket. Returns the XP taken back",
        params: &[("ref", "item ref")],
        run: |c, a| {
            let r = str_arg(&a, "ref")?;
            let taken = items::undo(&c.db()?, &r)?;
            Ok(json!({"ref": r, "taken": taken}))
        },
    },
    Tool {
        name: "item.unblock",
        desc: "Take an item out of waiting (adhd:KEY or source:ext_id): a ticket goes to todo, an external item goes to todo and queues a `status` outbox row for the source. Errors when an external item is not waiting",
        params: &[("ref", "item ref")],
        run: |c, a| {
            let r = str_arg(&a, "ref")?;
            items::unblock(&c.db()?, &r)?;
            Ok(json!({"ref": r, "status": "todo"}))
        },
    },
    Tool {
        name: "item.set_due",
        desc: "Set or clear due dates of items (source:ext_id) and tickets (adhd:KEY), all or nothing. The project's due_edits decides: write_back queues a `due` outbox row, override and local_only keep the date in ADHDev (local_only refuses an unmirrored external item)",
        params: &[("dues", "object {ref: \"YYYY-MM-DD\" or null}, one date per ref")],
        run: |c, a| {
            let dues: Option<Vec<(String, Option<String>)>> = a["dues"].as_object().and_then(|m| {
                m.iter().map(|(r, v)| (v.is_null() || v.is_string()).then(|| (r.clone(), v.as_str().map(String::from)))).collect()
            });
            let dues = dues.filter(|d| !d.is_empty()).ok_or_else(|| anyhow!("dues must be a non-empty object {{ref: \"YYYY-MM-DD\" or null}}"))?;
            Ok(json!({"set": items::set_due(&c.db()?, c.now(), &dues)?}))
        },
    },
    Tool {
        name: "item.mirror",
        desc: "Mirror an external item (ref) or several in one transaction (refs) as tickets in an ADHDev project (idempotent). Returns {ref, ticket}, or [{ref, ticket}] for refs",
        params: &[("ref", "external item ref, e.g. secretary:abc"), ("refs", "or a list of refs, all or nothing"), ("project", "ADHDev project"), ("repo", "optional repo; defaults to the project's repo")],
        run: |c, a| {
            let (conn, project, repo) = (c.db()?, str_arg(&a, "project")?, opt_str(&a, "repo"));
            if let Some(r) = opt_str(&a, "ref") {
                let key = items::mirror(&conn, &r, &project, repo.as_deref())?;
                return Ok(json!({"ref": r, "ticket": key}));
            }
            let refs: Option<Vec<String>> = a["refs"].as_array().and_then(|l| l.iter().map(|r| r.as_str().map(String::from)).collect());
            let refs = refs.filter(|r| !r.is_empty()).ok_or_else(|| anyhow!("ref or refs (a non-empty list of item refs) required"))?;
            let done = items::mirror_many(&conn, &refs, &project, repo.as_deref())?;
            Ok(Value::Array(done.into_iter().map(|(r, t)| json!({"ref": r, "ticket": t})).collect()))
        },
    },
    Tool {
        name: "ticket.start",
        desc: "Start a Claude session for a ticket in its own window of ADHDev's tmux; restarts Claude when it exited in that window, does nothing when it is running",
        params: &[("key", "ticket key")],
        run: |c, a| {
            let (conn, key) = (c.db()?, str_arg(&a, "key")?);
            if crate::acp::is_live(&conn, &key) {
                bail!(crate::util::Conflict(format!("{key} already has a Claude session in the dashboard (ACP); stop it first")));
            }
            panes::start_ticket(&conn, &c.tmux, &key)
        },
    },
    Tool {
        name: "ticket.link_meeting",
        desc: "Link a Palaver meeting to a ticket: saves notes and transcript as a file, and pastes a reference into the ticket's live session prompt (not submitted)",
        params: &[("key", "ticket key"), ("meeting_id", "Palaver meeting id"), ("why", "optional: why it is relevant")],
        run: |c, a| {
            palaver::link_meeting(&c.db()?, &c.tmux, &c.palaver_bin, &c.context_dir, &str_arg(&a, "key")?, &str_arg(&a, "meeting_id")?, &opt_str(&a, "why").unwrap_or_default())
        },
    },
    Tool {
        name: "ticket.auto_link_meetings",
        desc: "Start a Claude session that reads the ticket's Palaver meetings and links the relevant ones",
        params: &[("key", "ticket key")],
        run: |c, a| palaver::auto_link(&c.db()?, &c.tmux, &c.exe, &str_arg(&a, "key")?),
    },
    Tool {
        name: "ticket.for_change",
        desc: "Find the ticket behind a change: by session id, else repo path + branch, else a ticket key in the branch name",
        params: &[("session", "optional Claude session id"), ("repo_path", "optional repo toplevel path"), ("branch", "optional branch name")],
        run: |c, a| for_change(c, &c.db()?, opt_str(&a, "session"), opt_str(&a, "repo_path"), opt_str(&a, "branch")),
    },
    Tool {
        name: "ticket.where",
        desc: "Where a ticket's work is in git: branch, worktree, commits ahead of the default branch, merged, its PR (pr-mode projects only) and a state: proto|unshipped|pr_open|shipped|leftover. A merged PR closes a ticket in Ship",
        params: &[("key", "ticket key")],
        run: |c, a| crate::ship::where_is(c, &c.db()?, &str_arg(&a, "key")?),
    },
    Tool {
        name: "ticket.link_case",
        desc: "Link a Waypoint case to a ticket",
        params: &[("key", "ticket key"), ("case_id", "Waypoint case id"), ("title", "optional case title"), ("url", "optional case URL")],
        run: |c, a| {
            let (key, case_id) = (str_arg(&a, "key")?, str_arg(&a, "case_id")?);
            tickets::link_case(&c.db()?, &key, &case_id, &opt_str(&a, "title").unwrap_or_else(|| case_id.clone()), opt_str(&a, "url").as_deref())?;
            Ok(json!({"key": key, "case_id": case_id}))
        },
    },
    Tool {
        name: "review.case",
        desc: "The ticket's Waypoint case for Review: the linked one, else one Waypoint makes from the ticket and its Claude transcripts (then linked), as {case_id, url}; {error} when Waypoint does not answer",
        params: &[("key", "ticket key")],
        run: |c, a| crate::waypoint::case(&c.db()?, &str_arg(&a, "key")?),
    },
    Tool {
        name: "session.get",
        desc: "A Claude session: repo, toplevel path, cwd, branch, state, tmux window, ticket",
        params: &[("session", "Claude session id")],
        run: |c, a| {
            let id = str_arg(&a, "session")?;
            let conn = c.db()?;
            let s = crate::db::rows(&conn, "SELECT * FROM sessions WHERE id=?", [&id])?.into_iter().next().ok_or_else(|| anyhow!("no session {id}"))?;
            Ok(session_view(c, &conn, &s, &c.tmux.list_panes()))
        },
    },
    Tool { name: "palaver.projects", desc: "Palaver projects", params: &[], run: |c, _| palaver::projects(&c.palaver_bin).map(Value::Array) },
    Tool {
        name: "palaver.meetings",
        desc: "Meetings of a ticket's Palaver project, newest first",
        params: &[("key", "ticket key"), ("limit", "optional, default 50")],
        run: |c, a| palaver::meetings(&c.db()?, &c.palaver_bin, &str_arg(&a, "key")?, a["limit"].as_i64().unwrap_or(50)).map(Value::Array),
    },
    Tool {
        name: "palaver.coach",
        desc: "The latest call and Palaver's speaking-coach baseline",
        params: &[],
        run: |c, _| {
            let fresh = palaver::calls(&c.palaver_bin, &c.coach_file);
            if let Ok(mut g) = c.calls.lock() {
                *g = fresh.clone();
            }
            Ok(fresh)
        },
    },
    Tool { name: "pane.list", desc: "Panes in a ticket's adhd window", params: &[PANE_KEY], run: |c, a| Ok(serde_json::to_value(panes::list(&c.tmux, &sel(&a))?)?) },
    Tool {
        name: "pane.run",
        desc: "Run a long-running command (server, watcher) in a named pane of the ticket window; restarts it if the name exists",
        params: &[PANE_KEY, ("name", "pane name, e.g. backend"), ("cmd", "shell command"), ("cwd", "optional working directory")],
        run: |c, a| panes::run(&c.tmux, &sel(&a), &str_arg(&a, "name")?, &str_arg(&a, "cmd")?, opt_str(&a, "cwd").as_deref()),
    },
    Tool {
        name: "pane.layout",
        desc: "Re-arrange a ticket window: Claude on top, services in a strip below",
        params: &[PANE_KEY],
        run: |c, a| {
            let s = sel(&a);
            panes::layout(&c.tmux, &panes::window_id(&c.tmux, &s)?)?;
            Ok(serde_json::to_value(panes::list(&c.tmux, &s)?)?)
        },
    },
    Tool {
        name: "pane.logs",
        desc: "Last lines of a named pane",
        params: &[PANE_KEY, ("name", "pane name"), ("lines", "optional, default 40")],
        run: |c, a| Ok(Value::String(panes::logs(&c.tmux, &sel(&a), &str_arg(&a, "name")?, a["lines"].as_u64().unwrap_or(40) as u32)?)),
    },
    Tool { name: "pane.stop", desc: "Stop and close a named pane", params: &[PANE_KEY, ("name", "pane name")], run: |c, a| panes::stop(&c.tmux, &sel(&a), &str_arg(&a, "name")?) },
    Tool {
        name: "pane.up",
        desc: "Start the ticket project's default panes (project.set_services)",
        params: &[("key", "ticket key (or caller_pane of a session with a ticket)")],
        run: |c, a| {
            let conn = c.db()?;
            let mut s = sel(&a);
            if s.key.is_none() {
                s.key = s.caller_pane.as_deref().and_then(|p| ticket_of_pane(&conn, p));
            }
            panes::up(&conn, &c.tmux, &s)
        },
    },
    Tool {
        name: "note.add",
        desc: "Add a note (a post-it of what the user is after) to a session",
        params: &[("key", "session key"), ("title", "what you are after (may start empty)"), ("lines", "optional list of {text, mark: ok|open|null, ev: route node id|null}")],
        run: |c, a| notes::add(&c.db()?, &str_arg(&a, "key")?, a["title"].as_str().unwrap_or_default(), &a["lines"]),
    },
    Tool {
        name: "note.update",
        desc: "Edit a note: a new title keeps the old one struck through (an empty one is refused), lines replace the list, x/y place it",
        params: &[("id", "note id"), ("title", "optional"), ("lines", "optional list of {text, mark, ev}"), ("x", "optional"), ("y", "optional")],
        run: |c, a| notes::update(&c.db()?, int_arg(&a, "id")?, &a),
    },
    Tool {
        name: "note.pin",
        desc: "Pin or unpin a note; pinning a suggestion accepts it",
        params: &[("id", "note id"), ("pinned", "true | false")],
        run: |c, a| notes::pin(&c.db()?, int_arg(&a, "id")?, a["pinned"].as_bool().unwrap_or(true)),
    },
    Tool {
        name: "note.away",
        desc: "Put a note away or bring it back; nothing is deleted",
        params: &[("id", "note id"), ("away", "true | false")],
        run: |c, a| notes::away(&c.db()?, int_arg(&a, "id")?, a["away"].as_bool().unwrap_or(true)),
    },
    Tool {
        name: "note.dismiss",
        desc: "Delete a note Claude suggested, or one that never got a title",
        params: &[("id", "note id")],
        run: |c, a| notes::dismiss(&c.db()?, int_arg(&a, "id")?),
    },
    Tool {
        name: "note.list",
        desc: "A session's notes, oldest first",
        params: &[("key", "session key")],
        run: |c, a| Ok(json!({"notes": notes::list(&c.db()?, &str_arg(&a, "key")?)?})),
    },
    Tool {
        name: "unit.add",
        desc: "Add a unit (one failing test to make pass) to a ticket's ladder, after its last one. Returns the unit",
        params: &[("ticket", "ticket key"), ("title", "what the unit does"), ("test_name", "optional test name"), ("test_code", "optional test source"), ("check_cmd", "optional check command"), ("card", "optional card text"), ("files", "optional array of file paths")],
        run: |c, a| crate::units::add(&c.db()?, &a),
    },
    Tool {
        name: "unit.update",
        desc: "Change fields of a unit: title, test_name, test_code, check_cmd, card, files, status (todo|red|green|stopped), tries, help_level, red_msg, green_msg, secs, diff, change, steps, started, greened. Returns the unit",
        params: &[("id", "unit id"), ("...", "the fields to set; null clears red_msg, green_msg, secs, diff, change, started, greened")],
        run: |c, a| crate::units::update(&c.db()?, &a),
    },
    Tool {
        name: "unit.list",
        desc: "A ticket's units in order, as {units: [...]}; files and steps come back as JSON",
        params: &[("ticket", "ticket key")],
        run: |c, a| crate::units::list(&c.db()?, &str_arg(&a, "ticket")?).map(|u| json!({"units": u})),
    },
    Tool {
        name: "unit.delete",
        desc: "Delete a unit. The others keep their idx, so the order is unchanged",
        params: &[("id", "unit id")],
        run: |c, a| crate::units::delete(&c.db()?, int_arg(&a, "id")?),
    },
    Tool {
        name: "workbench.run",
        desc: "Run a check in a ticket's repo (Cargo only; the root needs a Cargo.toml): unit = cargo test <test>, check = cargo check --all-targets, test = cargo test, lint = cargo clippy --all-targets. Returns {kind, ok, code, secs, output (last ~200 lines), first_error (null on a pass)}",
        params: &[("ticket", "ticket key"), ("kind", "unit | check | test | lint"), ("test", "test name, for kind unit")],
        run: |c, a| crate::workbench::run(&c.db()?, &a),
    },
    Tool {
        name: "workbench.files",
        desc: "The repo's files (git ls-files --cached --others --exclude-standard) as {files: [paths relative to the repo root]}",
        params: &[("ticket", "ticket key")],
        run: |c, a| crate::workbench::files(&c.db()?, &str_arg(&a, "ticket")?),
    },
    Tool {
        name: "workbench.changes",
        desc: "What the ticket's branch changed: tracked files that differ from where it left main (or master; else HEAD) and untracked files, as {changes: {path: \"M\" | \"A\"}}",
        params: &[("ticket", "ticket key")],
        run: |c, a| crate::workbench::changes(&c.db()?, &str_arg(&a, "ticket")?),
    },
    Tool {
        name: "code.lines",
        desc: "Per-line git facts for a buffer as sent (unsaved edits included): which lines are added or modified against HEAD, which have removed text just above them, and the blame of the rest. `path` is relative to the ticket's repo. Returns {lines, added, modified, deleted (0-based lines), blame (one commit id or null per line; null = not in HEAD), commits: {id: {author, time, summary}}}",
        params: &[("ticket", "ticket key"), ("path", "file path relative to the repo root"), ("text", "the buffer's text")],
        run: |c, a| crate::code_lines::lines(&c.db()?, &a),
    },
    Tool {
        name: "wish.last_cycle",
        desc: "The tip of the wishlang journal of the repo's current branch (`refs/wish/…/journal/<branch>`) when Claude made it (author claude@wishlang): {journal, sha, message, files, lines}, where `lines` are the 0-based lines of `text` (the buffer as sent, for `path`) that this cycle wrote. Returns {cycle: null} when the repo has no journal or its tip is a save of yours",
        params: &[("ticket", "ticket key"), ("path", "file path relative to the repo root"), ("text", "the buffer's text")],
        run: |c, a| crate::wish_cycle::last_cycle(&c.db()?, &a),
    },
    Tool {
        name: "code.provenance",
        desc: "Who wrote each line of the buffer `text` of file `path` (relative to the ticket's repo, or absolute inside it): Claude or you. Blames the buffer on the repo's wishlang journal (refs/wish/<prefix>journal/<branch>, Claude = claude@wishlang) when it has one for the current branch, else on HEAD where commits co-authored by Claude count as Claude; uncommitted lines and files with no history are yours. Returns {lines: [{who: claude | you, sha: commit or null}], source}: one line per editor line (a trailing newline starts an empty last line), and what it blamed on: \"wishlang journal · <ref>\" or \"commits with a Claude co-author\"",
        params: &[("ticket", "ticket key"), ("path", "file path"), ("text", "the buffer's current text")],
        run: |c, a| crate::provenance::provenance(&c.db()?, &a),
    },
    Tool {
        name: "pseudo.summarise",
        desc: "Claude's pseudocode for one item of a file (a function, method or type), cached by its text: `head` (the declaration cut to its names), `outline` (one sentence) and `steps` (one line of pseudocode per run of lines, `depth` 1 for an outcome of the step above). `code` is the item's text; `path` (absolute, or relative to the repo of `ticket`) is the file it is in. Returns {head, outline, steps: [{start, end, text, depth}], secs, cached}, lines counted in `code` from 1; errors on a timeout (120 s) or a reply that is not the expected JSON. Calls `claude -p` (haiku; ADHD_CLAUDE overrides the binary)",
        params: &[("path", "absolute file path, or relative to the ticket's repo"), ("ticket", "optional ticket key whose repo `path` is relative to"), ("code", "the item's text")],
        run: |c, a| crate::pseudo::summarise(&c.db()?, &a),
    },
    Tool {
        name: "pseudo.sections",
        desc: "Claude's sections for a file, from its item list, cached by the list: `items` holds one `N| declaration` per item (N its first line, members indented under their container). Returns {summary, sections: [{start, title}], secs, cached}: each section starts at the N of its first item. Calls `claude -p` (haiku; ADHD_CLAUDE overrides the binary)",
        params: &[("path", "absolute file path, or relative to the ticket's repo"), ("ticket", "optional ticket key whose repo `path` is relative to"), ("items", "one `N| declaration` per line")],
        run: |c, a| crate::pseudo::sections(&c.db()?, &a),
    },
    Tool {
        name: "pseudo.rewrite",
        desc: "Rewrites lines start..end (1-based) of the buffer `text` so the function does what `pseudo` says, the reader's edited pseudocode with `>` before changed lines. Returns {code, steps: [{start, end, text, depth}], secs}: the new text of those lines and its steps counted in that text. Calls `claude -p` (sonnet, 240 s; ADHD_CLAUDE overrides the binary)",
        params: &[("path", "absolute file path, or relative to the ticket's repo"), ("ticket", "optional ticket key whose repo `path` is relative to"), ("text", "the buffer"), ("start", "first line of the function, 1-based"), ("end", "last line of the function, 1-based"), ("pseudo", "the function's pseudocode, one step per line, `>` before changed lines"), ("model", "optional claude model, sonnet by default")],
        run: |c, a| crate::pseudo::rewrite(&c.db()?, &a),
    },
    Tool {
        name: "lanes.summarise",
        desc: "Claude's one-line notes for the cards of the focus lanes (code that calls, is called by or tests the `symbol` in focus), in one call for the cards not cached. `what` is cached per card; `task`, a note on why the card matters for the ticket, per card and the ticket's title and body. Returns {cards: [{id, what, task?}], secs, cached}: `cached` counts the cards answered without Claude; ids Claude invents are dropped; errors on a timeout (90 s) or a reply without `cards`. Calls `claude -p` (ADHD_CLAUDE overrides the binary)",
        params: &[("ticket", "ticket key, whose title and body the task notes are for (none: no task notes)"), ("symbol", "the function in focus"), ("cards", "[{id, relation, code}]: a short id, how it relates to the symbol, its code")],
        run: |c, a| crate::lanes::summarise(&c.db()?, &a),
    },
    Tool {
        name: "piece.add",
        desc: "Blur lines of a file as one piece, with Claude's one-line summary of them. `start` and `end` are 0-based lines of `text`, the lines as the editor shows them; the piece is found again later by its first line's text. Returns {id, start, end, first, summary, error?}: `summary` is empty when Claude failed (then `error` says why) and the piece is kept. Calls `claude -p` (ADHD_CLAUDE overrides the binary)",
        params: &[("ticket", "ticket key, whose repo the file is in"), ("path", "file path relative to the repo"), ("start", "first line, 0-based"), ("end", "last line, 0-based, inclusive"), ("text", "the lines start..end")],
        run: |c, a| crate::pieces::add(&c.db()?, &a),
    },
    Tool {
        name: "piece.list",
        desc: "The pieces of one file, in order: {pieces: [{id, start, end, first, summary}]}",
        params: &[("ticket", "ticket key, whose repo the file is in"), ("path", "file path relative to the repo")],
        run: |c, a| crate::pieces::list(&c.db()?, &a),
    },
    Tool {
        name: "piece.delete",
        desc: "Remove a piece. Returns {deleted: id}",
        params: &[("id", "piece id")],
        run: |c, a| crate::pieces::delete(&c.db()?, &a),
    },
    Tool {
        name: "auto.start",
        desc: "Start an automatic run on a ticket's ladder: Claude (session `auto:<ticket>`, in the ticket's repo) works the units with a red check (test_name) one at a time, at most 3 tries each; the daemon records red_msg, steps, change, diff, secs on each unit. It answers Claude's file-edit and shell permissions inside the repo and leaves the rest pending. One run per ticket. Returns the status. Needs the daemon",
        params: &[("ticket", "ticket key"), ("autoplay", "optional: false stops after each green (default true)")],
        run: |c, a| crate::auto::start_tool(c, &a),
    },
    Tool {
        name: "auto.stop",
        desc: "Stop the ticket's automatic run and interrupt Claude's turn. Returns the status. Needs the daemon",
        params: &[("ticket", "ticket key")],
        run: |c, a| crate::auto::stop(c, &str_arg(&a, "ticket")?),
    },
    Tool {
        name: "auto.status",
        desc: "The ticket's automatic run: {ticket, session, running, autoplay, unit (id), idx, try, phase}; phase is \"idle\" when there was none. The units carry the rest. Needs the daemon",
        params: &[("ticket", "ticket key")],
        run: |c, a| crate::auto::status(c, &str_arg(&a, "ticket")?),
    },
    Tool {
        name: "shape.start",
        desc: "Start a Shape session: files a ticket in `project` and starts its Claude session with the Shape brief and your first message (the chat shows only the message). Returns {key}. Needs the daemon",
        params: &[("first", "the idea, a ticket, or just the itch"), ("project", "project name"), ("repo", "optional repo; defaults to the project main repo")],
        run: |c, a| crate::shape::start(c, &a),
    },
    Tool {
        name: "shape.file",
        desc: "File the TASK block of the ticket's newest Claude turn: sets the ticket's title and body (Goal, Scope, Rejected, the ladder as a checklist) and replaces its units with the ladder (title, card, and the red description in check_cmd). Errors when that turn has no TASK block, or a ladder line has no `red:`. Returns {ticket, title, body, units}",
        params: &[("ticket", "the Shape ticket key")],
        run: |c, a| crate::shape::file(&c.db()?, &str_arg(&a, "ticket")?),
    },
];

pub(crate) fn str_arg(a: &Value, k: &str) -> Result<String> {
    opt_str(a, k).ok_or_else(|| anyhow!("{k} required"))
}

pub(crate) fn int_arg(a: &Value, k: &str) -> Result<i64> {
    a[k].as_i64().ok_or_else(|| anyhow!("{k} must be an integer"))
}

pub(crate) fn opt_int(a: &Value, k: &str) -> Result<Option<i64>> {
    if a[k].is_null() {
        return Ok(None);
    }
    int_arg(a, k).map(Some)
}

fn num(a: &Value, k: &str, default: f64) -> Result<f64> {
    if a[k].is_null() {
        return Ok(default);
    }
    a[k].as_f64().ok_or_else(|| anyhow!("{k} must be a number"))
}

pub(crate) fn opt_str(a: &Value, k: &str) -> Option<String> {
    a[k].as_str().filter(|s| !s.is_empty()).map(String::from)
}

/// The arguments other than `skip`: the settings a tool writes.
fn fields_arg(a: &Value, skip: &[&str]) -> Map<String, Value> {
    a.as_object()
        .into_iter()
        .flatten()
        .filter(|(k, _)| !skip.contains(&k.as_str()))
        .map(|(k, v)| (k.clone(), v.clone()))
        .collect()
}

/// `key` or a non-empty `keys` list.
fn keys_arg(a: &Value) -> Result<Vec<String>> {
    if let Some(k) = opt_str(a, "key") {
        return Ok(vec![k]);
    }
    let keys: Option<Vec<String>> =
        a["keys"].as_array().and_then(|l| l.iter().map(|k| k.as_str().map(String::from)).collect());
    keys.filter(|k| !k.is_empty()).ok_or_else(|| anyhow!("key or keys (a non-empty list of ticket keys) required"))
}

/// The repo a call is about: explicit `repo`, else the calling session's, else the caller pane's session's.
fn caller_repo(conn: &Connection, a: &Value) -> Option<String> {
    opt_str(a, "repo")
        .or_else(|| {
            let s = opt_str(a, "session")?;
            conn.query_row("SELECT repo FROM sessions WHERE id=?", [s], |r| r.get(0)).optional().ok().flatten()
        })
        .or_else(|| {
            let pane = opt_str(a, "caller_pane")?;
            let pane = format!("adhd:{}", crate::tmux::strip_adhd(&pane).unwrap_or(&pane));
            conn.query_row("SELECT repo FROM sessions WHERE tmux_pane=? ORDER BY started DESC", [pane], |r| r.get(0))
                .optional()
                .ok()
                .flatten()
        })
}

/// An explicit ticket key wins over the caller's own pane.
fn sel(a: &Value) -> Sel {
    let key = opt_str(a, "key");
    Sel { caller_pane: if key.is_some() { None } else { opt_str(a, "caller_pane") }, key }
}

fn ticket_of_pane(conn: &Connection, pane: &str) -> Option<String> {
    let pane = format!("adhd:{}", crate::tmux::strip_adhd(pane).unwrap_or(pane));
    let sid: String = conn
        .query_row("SELECT id FROM sessions WHERE tmux_pane=? ORDER BY started DESC", [pane], |r| r.get(0))
        .optional()
        .ok()??;
    tickets::ticket_of_session(conn, &sid).ok()?.map(|t| t.key)
}

fn session_view(c: &Ctx, conn: &Connection, s: &Value, where_: &std::collections::BTreeMap<String, String>) -> Value {
    let sid = s["id"].as_str().unwrap_or("");
    let repo = s["repo"].as_str().unwrap_or("");
    json!({
        "session": sid, "repo": repo, "repo_path": tickets::repo_path(conn, repo).ok().flatten(), "cwd": s["cwd"],
        "branch": summary::branch_of(sid, s["cwd"].as_str().unwrap_or("")),
        "state": if s["ended"].is_string() { json!("ended") } else { s["state"].clone() }, "since": s["state_at"],
        "tmux": s["tmux_pane"].as_str().and_then(|p| where_.get(p)),
        "key": tickets::ticket_of_session(conn, sid).ok().flatten().map(|t| t.key),
        "pane": s["tmux_pane"], "alive": s["tmux_pane"].as_str().is_some_and(|p| where_.contains_key(p)) && c.db_path.exists(),
    })
}

fn ticket_view(c: &Ctx, conn: &Connection, t: &Ticket) -> Result<Value> {
    let where_ = c.tmux.list_panes();
    let sessions: Vec<Value> = crate::db::rows(conn, "SELECT * FROM sessions WHERE id IN (SELECT session FROM events WHERE ticket=? AND session IS NOT NULL) OR id=?", params![t.key, t.session])?
        .iter()
        .map(|s| session_view(c, conn, s, &where_))
        .collect();
    let mut v = serde_json::to_value(t)?;
    v["links"] = Value::Array(tickets::links(conn, &t.key)?);
    v["sessions"] = Value::Array(sessions);
    v["events"] = Value::Array(tickets::events(conn, &t.key)?);
    Ok(v)
}

/// First `[a-z]{2,5}-\d+` in a branch name, upper-cased: `feature/dem-7-x` gives `DEM-7`.
pub fn key_in_branch(branch: &str) -> Option<String> {
    let b: Vec<char> = branch.chars().collect();
    for i in 0..b.len() {
        for len in (2..=5).rev() {
            let end = i + len;
            if end < b.len()
                && b[i..end].iter().all(|c| c.is_ascii_alphabetic())
                && b[end] == '-'
                && b.get(end + 1).is_some_and(|c| c.is_ascii_digit())
            {
                let digits: String = b[end + 1..].iter().take_while(|c| c.is_ascii_digit()).collect();
                return Some(format!("{}-{digits}", b[i..end].iter().collect::<String>().to_uppercase()));
            }
        }
    }
    None
}

/// Join order for Waypoint: the Claude session id, then repo toplevel + branch, then a ticket key in the branch name.
fn for_change(
    c: &Ctx,
    conn: &Connection,
    session: Option<String>,
    repo_path: Option<String>,
    branch: Option<String>,
) -> Result<Value> {
    let found = |m: &str, t: &Ticket| -> Result<Value> { Ok(json!({"match": m, "ticket": ticket_view(c, conn, t)?})) };
    if let Some(t) = session.as_deref().and_then(|s| tickets::ticket_of_session(conn, s).ok().flatten()) {
        return found("session", &t);
    }
    if let (Some(path), Some(branch)) = (&repo_path, &branch) {
        let repo: Option<String> =
            conn.query_row("SELECT name FROM repos WHERE path=?", [path], |r| r.get(0)).optional()?;
        if let Some(repo) = repo {
            let mut st = conn.prepare("SELECT id, cwd FROM sessions WHERE repo=? ORDER BY started DESC")?;
            let rows = st
                .query_map([repo], |r| Ok((r.get::<_, String>(0)?, r.get::<_, Option<String>>(1)?)))?
                .collect::<std::result::Result<Vec<_>, _>>()?;
            for (id, cwd) in rows {
                if summary::branch_of(&id, cwd.as_deref().unwrap_or("")).as_deref() == Some(branch) {
                    if let Some(t) = tickets::ticket_of_session(conn, &id)? {
                        return found("branch", &t);
                    }
                }
            }
        }
    }
    if let Some(t) = branch.as_deref().and_then(key_in_branch).and_then(|k| tickets::find(conn, &k).ok().flatten()) {
        return found("key-in-branch", &t);
    }
    Ok(json!({"match": null, "ticket": null}))
}

pub fn call(ctx: &Ctx, name: &str, args: Value) -> Result<Value> {
    let tool = TOOLS.iter().find(|t| t.name == name).ok_or_else(|| anyhow!("no tool {name}"))?;
    (tool.run)(ctx, if args.is_null() { json!({}) } else { args })
}

pub fn describe() -> Value {
    Value::Array(
        TOOLS
            .iter()
            .map(|t| json!({"name": t.name, "desc": t.desc, "params": t.params.iter().map(|(k, d)| (k.to_string(), json!(d))).collect::<Map<String, Value>>()}))
            .collect(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::tempdir::Dir;
    use crate::tmux::Tmux;

    fn ctx() -> (Dir, Ctx) {
        let d = Dir::new();
        let c = Ctx::for_test(d.path(), Tmux::private("tools-unit"));
        (d, c)
    }

    fn t(c: &Ctx, name: &str, args: Value) -> Value {
        call(c, name, args).unwrap_or_else(|e| panic!("{name}: {e:#}"))
    }

    fn mk(c: &Ctx, repo: &str, project: Option<&str>) -> String {
        let conn = c.db().unwrap();
        tickets::create(
            &conn,
            NewTicket {
                repo: repo.into(),
                title: format!("t-{repo}"),
                project: project.map(String::from),
                ..Default::default()
            },
        )
        .unwrap()
    }

    #[test]
    fn note_tools_round_trip() {
        let (_d, c) = ctx();
        assert_eq!(t(&c, "note.add", json!({"key": "A-1"}))["title"], "", "a new note starts empty");
        let n = t(&c, "note.add", json!({"key": "A-1", "title": "Fast"}));
        let id = n["id"].clone();
        let n = t(&c, "note.update", json!({"id": id, "title": "Faster"}));
        assert_eq!(n["was"], json!(["Fast"]));
        assert!(call(&c, "note.update", json!({"id": id, "title": ""})).is_err());
        assert!(call(&c, "note.dismiss", json!({"id": id})).is_err());
        assert_eq!(t(&c, "note.pin", json!({"id": id, "pinned": true}))["pinned"], true);
        assert_eq!(t(&c, "note.list", json!({"key": "A-1"}))["notes"].as_array().unwrap().len(), 2);
    }

    #[test]
    fn item_and_ticket_tools_run_the_dash_flow() {
        let (_d, mut c) = ctx();
        c.clock = std::sync::Arc::new(|| 1_796_000_000_000);
        let conn = c.db().unwrap();
        crate::projects::set_repo(&conn, "P", "repo").unwrap();
        crate::items::ingest(&conn, c.now(), "secretary", &[json!({"ext_id": "n1", "title": "mail"})]).unwrap();
        let k = t(&c, "item.mirror", json!({"ref": "secretary:n1", "project": "P"}))["ticket"]
            .as_str()
            .unwrap()
            .to_string();
        assert_eq!(t(&c, "item.mirror", json!({"ref": "secretary:n1", "project": "P"}))["ticket"], k.as_str());
        let v = t(&c, "ticket.comment", json!({"key": k, "text": "looked at it"}));
        assert_eq!(v["events"].as_array().unwrap().last().unwrap()["text"], "looked at it");
        assert!(call(&c, "ticket.comment", json!({"key": k})).is_err(), "text is required");
        assert!(call(&c, "ticket.comment", json!({"key": "NOPE-1", "text": "x"})).is_err());
        assert_eq!(t(&c, "item.done", json!({"ref": "secretary:n1"}))["earned"], 10);
        assert_eq!(t(&c, "ticket.get", json!({"key": k}))["status"], "done");
        assert_eq!(t(&c, "item.undo", json!({"ref": "secretary:n1"}))["taken"], 10);
        let v = t(&c, "ticket.close", json!({"key": k, "summary": "shipped"}));
        assert_eq!(v["status"], "done");
        assert!(v["events"].as_array().unwrap().last().unwrap()["text"].as_str().unwrap().contains("shipped"));
        assert_eq!(crate::xp::total(&conn).unwrap(), 10);
        assert!(call(&c, "item.done", json!({})).is_err());
        assert!(call(&c, "item.mirror", json!({"ref": "secretary:n1"})).is_err(), "project is required");
        assert!(call(&c, "item.mirror", json!({"project": "P"})).is_err(), "ref or refs is required");
        assert!(call(&c, "item.mirror", json!({"refs": [], "project": "P"})).is_err());
        crate::items::ingest(&conn, c.now(), "secretary", &[json!({"ext_id": "n3", "title": "x"})]).unwrap();
        let v = t(&c, "item.mirror", json!({"refs": ["secretary:n3", "secretary:n1"], "project": "P"}));
        assert_eq!(v[1], json!({"ref": "secretary:n1", "ticket": k}));
        assert_eq!(v[0]["ref"], "secretary:n3");
        assert!(call(&c, "item.mirror", json!({"refs": ["secretary:n3", "secretary:zz"], "project": "P"})).is_err());
    }

    #[test]
    fn focus_and_round_tools_run_a_round_end_to_end() {
        let (_d, mut c) = ctx();
        let now = std::sync::Arc::new(std::sync::atomic::AtomicI64::new(1_796_000_000_000));
        let n = now.clone();
        c.clock = std::sync::Arc::new(move || n.load(std::sync::atomic::Ordering::SeqCst));
        let tick = |ms: i64| now.fetch_add(ms, std::sync::atomic::Ordering::SeqCst);
        let b = t(&c, "focus.start", json!({"planned_min": 25, "ref": "adhd:A-1"}));
        assert_eq!((b["kind"].as_str(), b["remaining_s"].as_i64()), (Some("focus"), Some(1500)));
        assert_eq!(t(&c, "focus.adjust", json!({"planned_min": 30}))["planned_min"], 30);
        assert!(call(&c, "focus.adjust", json!({"planned_min": 0})).is_err());
        assert!(
            call(&c, "focus.adjust", json!({})).is_err()
                && call(&c, "focus.adjust", json!({"planned_min": "x"})).is_err()
        );
        let r = t(
            &c,
            "round.start",
            json!({"planned_min": 20, "lineup": ["A-1", {"key": "B-2", "solo": true}], "fight": 3}),
        );
        assert_eq!((r["block"]["superseded"]["outcome"].as_str(), r["fight"].as_i64()), (Some("superseded"), Some(3)));
        assert!(call(&c, "round.start", json!({"planned_min": 20, "lineup": "A-1"})).is_err());
        tick(60_000);
        assert_eq!(t(&c, "round.read", json!({"seconds": 8.5}))["credited"], true);
        assert!(call(&c, "round.read", json!({"seconds": 0})).is_err());
        assert_eq!(t(&c, "round.prep", json!({"minutes": 2, "groomed": 1}))["pending"], 12);
        tick(19 * 60_000);
        let f = t(&c, "round.finish", json!({"outcome": "completed"}));
        assert_eq!((f["outcome"].as_str(), f["round"]["breakdown"]["prep"].as_i64()), (Some("completed"), Some(12)));
        assert_eq!(f["xp"], 20 * 2 + 12, "20 minutes at tier 1, plus the banked prep");
        assert_eq!(t(&c, "round.read", json!({"seconds": 5}))["credited"], false);
        let e = call(&c, "round.finish", json!({"outcome": "completed"})).unwrap_err();
        assert!(e.downcast_ref::<crate::util::NotFound>().is_some());
        assert!(call(&c, "round.finish", json!({"outcome": "won"})).is_err());
        let s = t(&c, "focus.start", json!({"planned_min": 1}));
        assert_eq!(s["superseded"], Value::Null);
        assert_eq!(t(&c, "focus.stop", json!({}))["outcome"], "completed");
        assert!(call(&c, "focus.stop", json!({"outcome": "abandoned"})).is_err(), "nothing runs");
    }

    #[test]
    fn project_set_account_files_a_project_and_clears_it() {
        let (_d, c) = ctx();
        mk(&c, "repo", Some("P"));
        t(&c, "project.set_account", json!({"project": "P", "account": " PSA "}));
        let conn = c.db().unwrap();
        let acc = |conn: &Connection| -> Option<String> {
            conn.query_row("SELECT account FROM projects WHERE name='P'", [], |r| r.get(0)).unwrap()
        };
        assert_eq!(acc(&conn).as_deref(), Some("PSA"));
        assert_eq!(
            conn.query_row("SELECT count(*) FROM accounts WHERE name='PSA'", [], |r| r.get::<_, i64>(0)).unwrap(),
            1
        );
        t(&c, "project.set_account", json!({"project": "P", "account": ""}));
        assert_eq!(acc(&conn), None);
        let e = call(&c, "project.set_account", json!({"project": "Nope", "account": "X"})).unwrap_err();
        assert!(e.downcast_ref::<crate::util::NotFound>().is_some());
        assert!(call(&c, "project.set_account", json!({"project": "P"})).is_err());
    }

    #[test]
    fn account_and_board_project_update_tools_write_settings() {
        let (_d, c) = ctx();
        crate::projects::ensure_account(&c.db().unwrap(), "A").unwrap();
        t(&c, "account.update", json!({"account": "A", "display_name": "Acme", "due_edits": "override"}));
        t(
            &c,
            "board_project.update",
            json!({"account": "A", "project": "P", "repo": "r", "account_fields": {"archive_days": 30}}),
        );
        let conn = c.db().unwrap();
        assert_eq!(crate::projects::due_mode(&conn, "A", "P").unwrap(), "override");
        assert_eq!(crate::projects::archive_days(&conn, "A", "P").unwrap(), 30);
        let e = call(&c, "account.update", json!({"account": "Nope", "kind": "client"})).unwrap_err();
        assert!(e.downcast_ref::<crate::util::NotFound>().is_some());
        assert!(call(&c, "account.update", json!({"account": "A", "bogus": 1})).is_err());
        assert!(call(&c, "board_project.update", json!({"account": "A", "project": "P", "account_fields": 3})).is_err());
    }

    #[test]
    fn item_set_due_takes_one_date_per_ref() {
        let (_d, mut c) = ctx();
        c.clock = std::sync::Arc::new(|| 1_796_000_000_000);
        let conn = c.db().unwrap();
        items::ingest(
            &conn,
            c.now(),
            "secretary",
            &[json!({"ext_id": "n1", "title": "a"}), json!({"ext_id": "n2", "title": "b"})],
        )
        .unwrap();
        let k = mk(&c, "r", None);
        let v = t(
            &c,
            "item.set_due",
            json!({"dues": {"secretary:n1": "2026-12-05", "secretary:n2": null, format!("adhd:{k}"): "2026-12-06"}}),
        );
        assert_eq!(v["set"], 3);
        let due: Option<String> = conn.query_row("SELECT due FROM items WHERE ext_id='n1'", [], |r| r.get(0)).unwrap();
        assert_eq!(due.as_deref(), Some("2026-12-05"));
        assert!(call(&c, "item.set_due", json!({})).is_err());
        assert!(call(&c, "item.set_due", json!({"dues": {}})).is_err());
        assert!(call(&c, "item.set_due", json!({"dues": {"secretary:n1": 5}})).is_err());
        assert!(
            call(&c, "item.set_due", json!({"dues": {"secretary:n1": "2026-12-07", "secretary:zz": null}})).is_err()
        );
        let due: Option<String> = conn.query_row("SELECT due FROM items WHERE ext_id='n1'", [], |r| r.get(0)).unwrap();
        assert_eq!(due.as_deref(), Some("2026-12-05"), "all or nothing");
    }

    #[test]
    fn registry_has_every_documented_tool() {
        let names: Vec<&str> = TOOLS.iter().map(|t| t.name).collect();
        for n in [
            "settings.get",
            "settings.set",
            "connections.status",
            "project.list",
            "project.overview",
            "project.link_palaver",
            "project.set_services",
            "project.set_ship",
            "project.loose_ends",
            "project.clean",
            "project.housekeep",
            "ticket.get",
            "ticket.where",
            "ticket.recent",
            "ticket.add",
            "ticket.update",
            "ticket.set_project",
            "ticket.links",
            "ticket.comment",
            "ticket.close",
            "item.done",
            "item.undo",
            "item.unblock",
            "item.mirror",
            "item.set_due",
            "project.set_account",
            "account.update",
            "board_project.update",
            "fight.join",
            "task.start",
            "session.branch",
            "fight.flee",
            "fight.defeat",
            "focus.start",
            "focus.adjust",
            "focus.stop",
            "focus.review",
            "round.start",
            "round.read",
            "round.finish",
            "round.prep",
            "quest.start",
            "quest.accept",
            "adventure.accept",
            "ticket.link_meeting",
            "ticket.auto_link_meetings",
            "ticket.for_change",
            "ticket.link_case",
            "review.case",
            "session.get",
            "palaver.projects",
            "palaver.meetings",
            "palaver.coach",
            "pane.list",
            "pane.run",
            "pane.logs",
            "pane.stop",
            "pane.up",
            "pane.layout",
            "adhd.summary",
            "unit.add",
            "unit.update",
            "unit.list",
            "unit.delete",
            "workbench.run",
            "workbench.files",
            "workbench.changes",
            "code.lines",
            "wish.last_cycle",
            "code.provenance",
            "pseudo.summarise",
            "pseudo.sections",
            "pseudo.rewrite",
            "lanes.summarise",
            "piece.add",
            "piece.list",
            "piece.delete",
            "auto.start",
            "auto.stop",
            "auto.status",
            "shape.start",
            "shape.file",
        ] {
            assert!(names.contains(&n), "{n}");
        }
        let mut sorted = names.clone();
        sorted.sort();
        sorted.dedup();
        assert_eq!(sorted.len(), names.len(), "no duplicate names");
        let d = describe();
        assert!(d.as_array().unwrap().iter().all(|t| t["desc"].as_str().is_some_and(|s| !s.is_empty())));
        assert!(call(&ctx().1, "nope", json!({})).is_err());
    }

    #[test]
    fn branch_keys_are_found_case_insensitively() {
        assert_eq!(key_in_branch("feature/dem-7-login").as_deref(), Some("DEM-7"));
        assert_eq!(key_in_branch("DEM-12").as_deref(), Some("DEM-12"));
        assert_eq!(key_in_branch("fix-nothing"), None);
        assert_eq!(key_in_branch("x-1"), None, "prefix needs two letters");
        assert_eq!(key_in_branch("bugfix/WISH-3").as_deref(), Some("WISH-3"));
    }

    #[test]
    fn for_change_joins_session_then_branch_then_key() {
        let (d, c) = ctx();
        let conn = c.db().unwrap();
        let by_session = mk(&c, "demo", None);
        let by_branch = mk(&c, "demo", None);
        let by_key = mk(&c, "demo", None);
        // a real git repo so the session's branch can be read
        let repo = d.path().join("demo");
        std::fs::create_dir_all(&repo).unwrap();
        let g = |a: &[&str]| {
            assert!(std::process::Command::new("git")
                .args(["-c", "user.name=t", "-c", "user.email=t@t"])
                .args(a)
                .current_dir(&repo)
                .output()
                .unwrap()
                .status
                .success())
        };
        g(&["init", "-q", "-b", "main"]);
        g(&["commit", "-q", "--allow-empty", "-m", "x"]);
        g(&["checkout", "-q", "-b", "work/thing"]);
        let repo_s = repo.to_string_lossy().to_string();
        conn.execute("INSERT OR REPLACE INTO repos VALUES('demo', ?)", [&repo_s]).unwrap();
        for (sid, key) in [("sess-a", &by_session), ("sess-b", &by_branch)] {
            conn.execute(
                "INSERT INTO sessions(id,repo,cwd,started) VALUES(?,?,?,?)",
                params![sid, "demo", repo_s, if sid == "sess-a" { "2026-01-01" } else { "2026-01-02" }],
            )
            .unwrap();
            conn.execute("UPDATE tickets SET session=?, status='doing' WHERE key=?", params![sid, key]).unwrap();
        }
        // 1. the session id wins, even when the branch points elsewhere
        let r = t(&c, "ticket.for_change", json!({"session": "sess-a", "repo_path": repo_s, "branch": "work/thing"}));
        assert_eq!((r["match"].as_str(), r["ticket"]["key"].as_str()), (Some("session"), Some(by_session.as_str())));
        // 2. repo path + branch: the newest session of the repo on that branch
        let r = t(&c, "ticket.for_change", json!({"repo_path": repo_s, "branch": "work/thing"}));
        assert_eq!((r["match"].as_str(), r["ticket"]["key"].as_str()), (Some("branch"), Some(by_branch.as_str())));
        // 3. a ticket key in the branch name
        let branch = format!("feat/{}-x", by_key.to_lowercase());
        let r = t(&c, "ticket.for_change", json!({"repo_path": "/elsewhere", "branch": branch}));
        assert_eq!((r["match"].as_str(), r["ticket"]["key"].as_str()), (Some("key-in-branch"), Some(by_key.as_str())));
        assert!(r["ticket"]["links"].is_array() && r["ticket"]["sessions"].is_array());
        // nothing matches
        let r = t(&c, "ticket.for_change", json!({"branch": "main"}));
        assert!(r["match"].is_null() && r["ticket"].is_null());
    }

    #[test]
    fn set_ship_and_phase_tools() {
        let (_d, c) = ctx();
        let k = mk(&c, "demo", Some("P"));
        let r = t(&c, "project.set_ship", json!({"project": "P", "ship_mode": "pr", "after_ship": "make"}));
        assert_eq!((r["ship_mode"].as_str(), r["after_ship"].as_str()), (Some("pr"), Some("make")));
        assert!(r["repo_path"].is_null() && r["default_branch"].is_null());
        assert!(call(&c, "project.set_ship", json!({"project": "P", "ship_mode": "x"})).is_err());
        assert!(t(&c, "project.set_ship", json!({"project": "P", "ship_mode": null}))["ship_mode"].is_null());
        let v = t(&c, "ticket.update", json!({"key": k, "phase": "proto", "ready": true}));
        assert_eq!(
            (v["phase"].as_str(), v["ready"].as_bool(), v["confirmed"].as_bool()),
            (Some("proto"), Some(true), Some(false))
        );
        assert!(call(&c, "ticket.update", json!({"key": k, "phase": "later"})).is_err());
        assert_eq!(t(&c, "ticket.get", json!({"key": k}))["phase"], "proto");
    }

    #[test]
    fn ticket_add_repo_fallback_chain() {
        let (_d, c) = ctx();
        let conn = c.db().unwrap();
        for _ in 0..4 {
            mk(&c, "main-repo", Some("P"));
        }
        mk(&c, "other", Some("P"));
        conn.execute("INSERT INTO sessions(id,repo,cwd,started,tmux_pane) VALUES('s9','session-repo','/x','2026-01-01','adhd:%5')", []).unwrap();
        let repo_of = |k: &Value| tickets::get(&conn, k["key"].as_str().unwrap()).unwrap().repo;
        // explicit repo > session > caller pane > project main repo
        assert_eq!(
            repo_of(&t(
                &c,
                "ticket.add",
                json!({"project": "P", "title": "a", "repo": "explicit", "session": "s9", "caller_pane": "%5"})
            )),
            "explicit"
        );
        assert_eq!(
            repo_of(&t(&c, "ticket.add", json!({"project": "P", "title": "b", "session": "s9", "caller_pane": "%5"}))),
            "session-repo"
        );
        assert_eq!(
            repo_of(&t(&c, "ticket.add", json!({"project": "P", "title": "c", "caller_pane": "%5"}))),
            "session-repo"
        );
        assert_eq!(repo_of(&t(&c, "ticket.add", json!({"project": "P", "title": "d"}))), "main-repo");
        // a new project is created, homed in the caller's repo; without any repo it stays uncreated
        assert!(call(&c, "ticket.add", json!({"project": "missing", "title": "x"})).is_err());
        assert!(!projects::exists(&conn, "missing").unwrap());
        let r = t(&c, "ticket.add", json!({"project": "New one", "title": "x", "session": "s9"}));
        assert_eq!(r["new_project"], true);
        assert_eq!(projects::main_repo(&conn, "New one").unwrap().as_deref(), Some("session-repo"));
        assert_eq!(t(&c, "ticket.add", json!({"project": "New one", "title": "y"}))["new_project"], false);
        let r = t(&c, "ticket.add", json!({"project": "P", "title": "e", "cluster": "ui", "session": "s9"}));
        let tk = tickets::get(&conn, r["key"].as_str().unwrap()).unwrap();
        assert_eq!(tk.cluster.as_deref(), Some("ui"));
        assert!(tickets::events(&conn, &tk.key).unwrap().iter().any(|e| e["text"] == "added from a Claude session"));
    }

    #[test]
    fn bulk_ticket_tools_are_all_or_nothing() {
        let (_d, c) = ctx();
        let conn = c.db().unwrap();
        let (a, b) = (mk(&c, "r", Some("P")), mk(&c, "r", Some("P")));
        let status = |k: &str| tickets::get(&conn, k).unwrap().status;
        assert_eq!(t(&c, "ticket.update", json!({"key": a, "priority": 1}))["priority"], 1);
        assert!(call(&c, "ticket.update", json!({"keys": [a, "NOPE-1"], "status": "backlog"})).is_err());
        assert_eq!(status(&a), "todo");
        assert_eq!(t(&c, "ticket.update", json!({"keys": [a, b], "status": "backlog"})).as_array().unwrap().len(), 2);
        assert_eq!((status(&a), status(&b)), ("backlog".into(), "backlog".into()));
        assert!(call(&c, "ticket.update", json!({"keys": [], "status": "todo"})).is_err());
        t(&c, "ticket.set_project", json!({"keys": [a, b], "project": "Q"}));
        assert_eq!(tickets::list(&conn, Some("Q")).unwrap().len(), 2);
        assert_eq!(t(&c, "ticket.list", json!({"project": "Q"})).as_array().unwrap().len(), 2);
        assert!(call(&c, "ticket.delete", json!({"keys": [a, "NOPE-1"]})).is_err());
        assert!(tickets::find(&conn, &a).unwrap().is_some());
        assert_eq!(t(&c, "ticket.delete", json!({"keys": [a, b]}))["deleted"], json!([a, b]));
        assert!(tickets::list(&conn, None).unwrap().is_empty());
    }

    #[test]
    fn project_tools_create_rename_and_delete() {
        let (_d, c) = ctx();
        let conn = c.db().unwrap();
        assert_eq!(t(&c, "project.create", json!({"project": "Fresh", "repo": "r"}))["project"], "Fresh");
        assert_eq!(projects::main_repo(&conn, "Fresh").unwrap().as_deref(), Some("r"));
        let k = mk(&c, "r", Some("Fresh"));
        t(&c, "project.rename", json!({"project": "Fresh", "to": "Ripe"}));
        assert_eq!(tickets::get(&conn, &k).unwrap().project.as_deref(), Some("Ripe"));
        assert_eq!(t(&c, "project.delete", json!({"project": "Ripe"}))["unassigned"], 1);
        assert!(call(&c, "project.delete", json!({"project": "Ripe"})).is_err());
    }

    #[test]
    fn every_tool_the_tui_calls_exists() {
        let sources = [
            include_str!("tui/app.rs"),
            include_str!("tui/queue.rs"),
            include_str!("tui/projects.rs"),
            include_str!("tui/settings.rs"),
            include_str!("tui/travel.rs"),
            include_str!("tui/widgets.rs"),
            include_str!("tui/api.rs"),
            include_str!("tui/bindings.rs"),
            include_str!("tui/mod.rs"),
        ];
        let mut used = vec![];
        for src in sources {
            for part in src.split("tool(\"").skip(1) {
                if let Some(name) = part.split('"').next() {
                    used.push(name.to_string());
                }
            }
        }
        assert!(used.len() > 10, "found the TUI's tool calls: {used:?}");
        for name in used {
            assert!(TOOLS.iter().any(|t| t.name == name), "the TUI calls `{name}`, which the daemon does not have");
        }
    }

    #[test]
    fn ticket_add_to_a_project_without_tickets() {
        let (_d, c) = ctx();
        let conn = c.db().unwrap();
        // a project named after a known repo (as onboarding creates them)
        conn.execute("INSERT INTO repos(name,path) VALUES('ticket-cockpit','/r/ticket-cockpit')", []).unwrap();
        tickets::ensure_project(&conn, "ticket-cockpit").unwrap();
        let r = t(&c, "ticket.add", json!({"project": "ticket-cockpit", "title": "first"}));
        assert_eq!(tickets::get(&conn, r["key"].as_str().unwrap()).unwrap().repo, "ticket-cockpit");
        // an explicit home repo wins over the name and over where tickets ended up
        projects::set_repo(&conn, "Toolbox", "cogitator").unwrap();
        let r = t(&c, "ticket.add", json!({"project": "Toolbox", "title": "x"}));
        assert_eq!(tickets::get(&conn, r["key"].as_str().unwrap()).unwrap().repo, "cogitator");
        // nothing to go on: a clear error
        tickets::ensure_project(&conn, "Empty").unwrap();
        assert!(call(&c, "ticket.add", json!({"project": "Empty", "title": "x"})).is_err());
    }

    #[test]
    fn overview_tool_clusters_and_includes_live_sessions() {
        let (_d, c) = ctx();
        let a = mk(&c, "r", Some("P"));
        let b = mk(&c, "r", Some("P"));
        t(&c, "ticket.update", json!({"key": a, "cluster": "zeta"}));
        let o = t(&c, "project.overview", json!({"project": "P"}));
        let keys: Vec<&str> = o["todo"].as_array().unwrap().iter().map(|x| x["key"].as_str().unwrap()).collect();
        assert_eq!(keys, [a.as_str(), b.as_str()], "clustered first, unsorted last");
        assert_eq!(o["clusters"], json!(["zeta"]));
        assert!(call(&c, "project.overview", json!({"project": "none"})).is_err());
    }

    #[test]
    fn settings_projects_and_links_through_tools() {
        let (_d, c) = ctx();
        assert_eq!(t(&c, "settings.get", json!({})).as_array().unwrap().len(), 7);
        t(&c, "settings.set", json!({"key": "queue_width", "value": 45}));
        let s = t(&c, "settings.get", json!({}));
        assert_eq!(s.as_array().unwrap().iter().find(|x| x["key"] == "queue_width").unwrap()["value"], 45);
        assert!(call(&c, "settings.set", json!({"key": "queue_width", "value": "wide"})).is_err());
        t(&c, "settings.set", json!({"key": "queue_width", "value": null}));
        let k = mk(&c, "r", None);
        t(&c, "ticket.set_project", json!({"key": k, "project": "New"}));
        t(&c, "project.link_palaver", json!({"project": "New", "palaver": "PV"}));
        t(&c, "project.set_services", json!({"project": "New", "services": [{"name": "a", "cmd": "b"}]}));
        assert_eq!(t(&c, "project.list", json!({}))[0]["palaver"], "PV");
        t(&c, "ticket.link_case", json!({"key": k, "case_id": "case-1", "url": "http://x"}));
        let tk = t(&c, "ticket.get", json!({"key": k}));
        assert_eq!(tk["links"][0]["kind"], "waypoint");
        assert_eq!(tk["project"], "New");
        assert!(call(&c, "project.set_services", json!({"project": "New", "services": "no"})).is_err());
    }

    #[test]
    fn caller_pane_is_dropped_when_a_key_is_given() {
        let s = sel(&json!({"key": "A-1", "caller_pane": "%3"}));
        assert_eq!((s.key.as_deref(), s.caller_pane), (Some("A-1"), None));
        let s = sel(&json!({"caller_pane": "%3"}));
        assert_eq!((s.key, s.caller_pane.as_deref()), (None, Some("%3")));
    }
}
