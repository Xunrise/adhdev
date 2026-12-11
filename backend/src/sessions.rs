//! Claude Code sessions as the hooks report them: a small state machine plus the context
//! text injected at SessionStart.
//! States: working (prompt submitted or tool running), needs (permission prompt or open question),
//! turn (Claude stopped, waiting for the user), ended.
use crate::tickets;
use crate::tmux::{PaneRef, Tmux};
use crate::util::{git, now_iso, truncate};
use anyhow::Result;
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

/// What the hook reads from its process environment, injectable for tests.
#[derive(Debug, Default, Clone)]
pub struct HookEnv {
    pub tmux: Option<String>,
    pub tmux_pane: Option<String>,
    pub tk_issue: Option<String>,
    /// Set by ADHDev for the Claude of an ACP session (`ADHD_ACP=1`): its hooks are not a tmux session.
    pub acp: bool,
    /// How Claude should call ADHDev CLI.
    pub exe: String,
}

impl HookEnv {
    pub fn from_process() -> Self {
        HookEnv {
            tmux: std::env::var("TMUX").ok().filter(|s| !s.is_empty()),
            tmux_pane: std::env::var("TMUX_PANE").ok().filter(|s| !s.is_empty()),
            tk_issue: std::env::var("TK_ISSUE").ok().filter(|s| !s.is_empty()),
            acp: std::env::var("ADHD_ACP").is_ok_and(|v| v == "1"),
            exe: std::env::current_exe().map(|p| p.to_string_lossy().into_owned()).unwrap_or_else(|_| "adhd".into()),
        }
    }

    /// True when the process runs in ADHDev's own tmux server (the socket name is the TMUX path's basename).
    pub fn on_adhd(&self, tmux: &Tmux) -> bool {
        self.tmux
            .as_deref()
            .and_then(|t| t.split(',').next())
            .and_then(|p| Path::new(p).file_name())
            .is_some_and(|n| n.to_string_lossy() == tmux.adhd_sock)
    }
}

pub fn set_state(conn: &Connection, tmux: &Tmux, id: &str, state: &str, detail: &str) -> Result<()> {
    let before: Option<(Option<String>, Option<String>)> = conn
        .query_row("SELECT state, tmux_pane FROM sessions WHERE id=?", [id], |r| Ok((r.get(0)?, r.get(1)?)))
        .optional()?;
    let now = now_iso();
    conn.execute(
        "UPDATE sessions SET state=?, state_detail=?, state_at=?, last_seen=? WHERE id=?",
        params![state, detail, now, now, id],
    )?;
    // mirrored onto ADHDev pane so tmux key bindings can depend on it (Esc while working asks first)
    if let Some((old, Some(pane))) = before {
        if pane.starts_with("adhd:") && old.as_deref() != Some(state) {
            if let Ok(p) = PaneRef::parse(&pane) {
                let _ = tmux.set_pane_option(&p, "@tk_state", state);
            }
        }
    }
    Ok(())
}

fn questions(input: &Value) -> String {
    input["questions"]
        .as_array()
        .map(|qs| qs.iter().filter_map(|q| q["question"].as_str()).collect::<Vec<_>>().join("\n"))
        .unwrap_or_default()
}

/// Last assistant text, or the open AskUserQuestion's questions, from the tail of a transcript.
pub fn last_assistant_text(path: &str) -> Option<String> {
    let mut f = std::fs::File::open(path).ok()?;
    let len = f.metadata().ok()?.len();
    f.seek(SeekFrom::Start(len.saturating_sub(300_000))).ok()?;
    let mut buf = Vec::new();
    f.read_to_end(&mut buf).ok()?;
    for line in String::from_utf8_lossy(&buf).lines().rev() {
        let Ok(v) = serde_json::from_str::<Value>(line) else { continue };
        let m = &v["message"];
        let Some(content) = m["content"].as_array().filter(|_| m["role"] == "assistant") else { continue };
        let ask = content.iter().find(|c| c["type"] == "tool_use" && c["name"] == "AskUserQuestion");
        let text = match ask {
            Some(a) => questions(&a["input"]),
            None => content
                .iter()
                .filter(|c| c["type"] == "text")
                .filter_map(|c| c["text"].as_str())
                .collect::<Vec<_>>()
                .join("\n")
                .trim()
                .to_string(),
        };
        if !text.is_empty() {
            return Some(text);
        }
    }
    None
}

pub fn describe_tool(name: &str, input: &Value) -> String {
    let arg = ["file_path", "command", "pattern", "description", "url"]
        .iter()
        .find_map(|k| {
            input[k]
                .as_str()
                .filter(|s| !s.is_empty())
                .map(|s| if *k == "file_path" { basename(s) } else { s.to_string() })
        })
        .unwrap_or_default();
    format!("{name} {}", truncate(arg.lines().next().unwrap_or(""), 60)).trim().to_string()
}

fn basename(p: &str) -> String {
    Path::new(p).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()
}

fn s<'a>(v: &'a Value, k: &str) -> &'a str {
    v[k].as_str().unwrap_or("")
}

/// Handles one hook event. Returns text for Claude's context (SessionStart only).
pub fn handle(conn: &Connection, tmux: &Tmux, env: &HookEnv, h: &Value) -> Result<String> {
    let sid = s(h, "session_id");
    if sid.is_empty() || env.acp {
        return Ok(String::new());
    }
    let cwd = s(h, "cwd");
    let event = s(h, "hook_event_name");
    // sessions that started before ADHDev was installed (or while it was down) register on their next event
    if event != "SessionStart" && event != "SessionEnd" {
        let known: bool =
            conn.query_row("SELECT count(*) FROM sessions WHERE id=?", [sid], |r| r.get::<_, i64>(0))? > 0;
        if !known {
            register(conn, tmux, env, h)?;
        }
    }
    match event {
        "SessionStart" => return session_start(conn, tmux, env, h),
        "Stop" => {
            let msg = Some(s(h, "last_assistant_message").to_string())
                .filter(|m| !m.is_empty())
                .or_else(|| last_assistant_text(s(h, "transcript_path")));
            conn.execute(
                "UPDATE sessions SET head_end=?, last_message=? WHERE id=?",
                params![git(cwd, &["rev-parse", "HEAD"]), msg.map(|m| truncate(&m, 400)), sid],
            )?;
            set_state(conn, tmux, sid, "turn", "")?;
        }
        "SessionEnd" => {
            conn.execute(
                "UPDATE sessions SET ended=?, head_end=? WHERE id=?",
                params![now_iso(), git(cwd, &["rev-parse", "HEAD"]), sid],
            )?;
            set_state(conn, tmux, sid, "ended", "")?;
        }
        "UserPromptSubmit" => {
            conn.execute("INSERT INTO prompts VALUES(?,?)", params![sid, now_iso()])?;
            conn.execute("UPDATE sessions SET last_prompt=? WHERE id=?", params![truncate(s(h, "prompt"), 300), sid])?;
            set_state(conn, tmux, sid, "working", "thinking")?;
        }
        ev @ ("PreToolUse" | "PostToolUse") => {
            let what = describe_tool(s(h, "tool_name"), &h["tool_input"]);
            if ev == "PreToolUse" {
                let raw: Option<String> =
                    conn.query_row("SELECT trail FROM sessions WHERE id=?", [sid], |r| r.get(0)).optional()?.flatten();
                let mut trail: Vec<Value> = raw.and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
                trail.push(json!({"what": what, "at": now_iso()}));
                let keep = trail.split_off(trail.len().saturating_sub(5));
                conn.execute("UPDATE sessions SET trail=? WHERE id=?", params![serde_json::to_string(&keep)?, sid])?;
            }
            if ev == "PreToolUse" && s(h, "tool_name") == "AskUserQuestion" {
                conn.execute(
                    "UPDATE sessions SET last_message=? WHERE id=?",
                    params![questions(&h["tool_input"]), sid],
                )?;
                set_state(conn, tmux, sid, "needs", "asks a question")?;
            } else {
                set_state(conn, tmux, sid, "working", &what)?;
            }
        }
        "Notification" => {
            let msg = s(h, "message");
            if s(h, "notification_type") == "permission_prompt" || msg.to_lowercase().contains("permission") {
                set_state(conn, tmux, sid, "needs", if msg.is_empty() { "permission" } else { msg })?;
            }
        }
        _ => {}
    }
    Ok(String::new())
}

/// Records a session (repo, cwd, start HEAD, tmux pane, transcript). Returns whether it runs in ADHDev's tmux.
fn register(conn: &Connection, tmux: &Tmux, env: &HookEnv, h: &Value) -> Result<bool> {
    let (sid, cwd) = (s(h, "session_id"), s(h, "cwd"));
    let now = now_iso();
    conn.execute(
        "INSERT INTO sessions(id,repo,cwd,started,last_seen,head_start) VALUES(?,?,?,?,?,?)
         ON CONFLICT(id) DO UPDATE SET last_seen=excluded.last_seen",
        params![sid, tickets::repo_at(conn, cwd)?, cwd, now, now, git(cwd, &["rev-parse", "HEAD"])],
    )?;
    let on_adhd = env.on_adhd(tmux);
    if let Some(pane) = &env.tmux_pane {
        let pane = format!("{}{pane}", if on_adhd { "adhd:" } else { "" });
        conn.execute("UPDATE sessions SET tmux_pane=? WHERE id=?", params![pane, sid])?;
    }
    conn.execute("UPDATE sessions SET transcript=? WHERE id=?", params![h["transcript_path"].as_str(), sid])?;
    Ok(on_adhd)
}

fn session_start(conn: &Connection, tmux: &Tmux, env: &HookEnv, h: &Value) -> Result<String> {
    let sid = s(h, "session_id");
    let on_adhd = register(conn, tmux, env, h)?;
    let issue = env.tk_issue.as_deref().map(|k| tickets::find(conn, k)).transpose()?.flatten();
    if let Some(t) = &issue {
        if t.status != "doing" || t.session.as_deref() != Some(sid) {
            tickets::claim(conn, &t.key, sid)?;
        }
    }
    set_state(conn, tmux, sid, "turn", "")?;
    let project = project_of(conn, issue.as_ref(), tickets::repo_at(conn, s(h, "cwd"))?.as_str())?;
    Ok(context_text(conn, env, sid, issue.as_ref(), project.as_deref(), on_adhd))
}

/// The ADHDev project a session works in: its ticket's, else the one its repo belongs to.
pub fn project_of(conn: &Connection, ticket: Option<&tickets::Ticket>, repo: &str) -> Result<Option<String>> {
    match ticket.and_then(|t| t.project.clone()) {
        Some(p) => Ok(Some(p)),
        None => crate::projects::of_repo(conn, repo),
    }
}

/// How work is done in a project's repos: the prototype, requirements, plan, build and ship loop with its gates.
/// Every session in such a repo gets it, from the hook or, for the sessions the app starts, the system prompt.
/// `sid` is the session id for the CLI calls (None leaves the `--session` parts out).
pub fn workflow_text(
    conn: &Connection,
    x: &str,
    sid: Option<&str>,
    p: &str,
    ticket: Option<&tickets::Ticket>,
) -> Result<String> {
    let key = ticket.map_or("KEY", |t| t.key.as_str());
    let (flag, in_json) = match sid {
        Some(s) => (format!(" --session {s}"), format!(",\"session\":\"{s}\"")),
        None => Default::default(),
    };
    let track = match ticket {
        Some(t) => format!("This session is tracked as ticket {}.", t.key),
        None => format!(
            "This session has no ticket yet. If the user's first message asks for work (not a question or a status check), \
             file it right away without asking: `{x} tool ticket.add '{{\"project\":\"{p}\",\"title\":\"…\",\"body\":\"…\"{in_json}}}'`, \
             then `{x} claim KEY{flag}` and `{x} tool ticket.update '{{\"key\":\"KEY\",\"phase\":\"proto\"}}'`, and say so in \
             one line: \"Tracking this as KEY ‘title’.\" No question, and never file twice."
        ),
    };
    let (mode, after) = crate::projects::ship_of(conn, p)?;
    let ship = if mode.as_deref() == Some("pr") {
        "push the branch and open a pull request with `gh pr create`. Leave the PR open and do NOT close the ticket: \
         ADHDev closes it when the PR merges. Remove the worktrees and branches of anything already merged."
            .to_string()
    } else {
        let after = after.map_or(String::new(), |a| {
            format!(
                " Then run `{a}` on the default branch and record its last lines with `{x} comment {key} \"…\"{flag}`."
            )
        });
        format!(
            "merge --no-ff into the default branch, run the tests there, and push if there is a remote (if there is none, \
             say so in one line).{after} Remove the merged worktrees and branches and close the ticket with a one-line \
             summary (`{x} close {key} --summary \"…\"{flag}`)."
        )
    };
    let phase = |ph: &str| format!("`{x} tool ticket.update '{{\"key\":\"{key}\",\"phase\":\"{ph}\"}}'`");
    Ok(format!(
        "\n\nThis repo belongs to ADHDev project \"{p}\". {track}\n\
\n\
How work is done here (the user expects this without asking for it):\n\
Skip straight to step 3 for bug fixes with one obvious root cause, refactors, config/doc edits and questions.\n\
1. Prototype. In a throwaway worktree (`git worktree add ../<repo>-proto-<slug> -b proto/<key>-<slug>`, <key> being the ticket key in lowercase), build the smallest change that makes the behaviour observable: hardcoded values, no tests. For UI, offer to mock it on a design canvas first. For functional changes, punch one thin path through every real layer. Then serve it (running dev server > restart the app > a one-off script) and drive it yourself; report what you observed, never ask the user to go check. Ask whether that is the behaviour they want (AskUserQuestion for discrete options). Loop on feedback; leave the loop only on their explicit yes (\"Feels right\"). Then mark the ticket (`ticket.update` with `\"confirmed\":true,\"ready\":true`) and stop with one line: \"Write the requirements?\"\n\
2. Requirements, when asked. Write them from the conversation and the prototype's real behaviour, not the first prompt: behaviour, edge cases found, what was rejected. Short bullets. Then stop: the user reviews them before any plan.\n\
3. Plan, when the user approves the requirements. Read the prototype, then throw it away. Plan the clean implementation (seams, existing utilities, naming, errors, tests that pin the behaviour) and wait for approval. At the plan stop, write the plan's steps into the ticket body as `- [ ] step` lines (`ticket.update` with `body`, keeping the rest of the body); during the build, tick them (`- [x]`).\n\
4. Build. Delete the proto worktree and branch; implement in a fresh worktree off the up-to-date default branch (`feat/<key>-<slug>`); run the repo's tests and linters; commit atomically in the repo's style.\n\
5. Ship, when the user says ship / merge / done: {ship} Never force-push. If several worktrees were merged, clean them all up.\n\
Set the phase when you enter a step: {} (proto, spec, plan, build or ship). When you stop and wait for the user at a gate, add `\"ready\":true`. A phase change clears it.\n\
When the user mentions an idea that is not this session's work, file it instead of doing it: `{x} tool ticket.add '{{\"project\":\"{p}\",\"title\":\"…\"{in_json}}}'`, and say so in one line.\n\
Subagents: pass a model (haiku for mechanical checks and log digests, sonnet by default, opus only for design and hard debugging). Never run profilers or other large-output tools without asking first; parallel worktrees share one build cache.",
        phase("…")
    ))
}

/// What Claude is told at SessionStart: how to use ADHDev tools, plus the project and tmux paragraphs when they apply.
pub fn context_text(
    conn: &Connection,
    env: &HookEnv,
    sid: &str,
    issue: Option<&tickets::Ticket>,
    project: Option<&str>,
    on_adhd: bool,
) -> String {
    let x = &env.exe;
    let mut t = format!(
        "Local ticket tracker (ADHDev). Session id: {sid}. Commands: `{x} ready`, `{x} show KEY`, `{x} add \"title\" \"body\"`,\n`{x} claim KEY --session {sid}`, `{x} comment KEY \"text\" --session {sid}`, `{x} close KEY --summary \"...\" --session {sid}`.\nWhen you work on a ticket, claim it first and close it with a short summary when done.\nProjects: `{x} tool project.list`; `{x} tool ticket.add '{{\"project\":\"…\",\"title\":\"…\",\"session\":\"{sid}\"}}'` files a ticket and creates the project if it is new (say so in one line); `project.create`, `project.rename`, `project.delete`, and `ticket.update` / `ticket.set_project` / `ticket.delete` with `\"keys\":[…]` for several tickets at once."
    );
    if let Some(i) = issue {
        t += &format!("\nThis session was started for ticket {} (already claimed): {}\n{}", i.key, i.title, i.body);
    }
    if let Some(p) = project {
        match workflow_text(conn, x, Some(sid), p, issue) {
            Ok(w) => t += &w,
            Err(e) => eprintln!("adhd hook: workflow text: {e:#}"),
        }
    }
    if on_adhd {
        let project = project.map(|p| format!(" (project {p})")).unwrap_or_default();
        t += &format!(
            "\n\nYou run inside ADHDev's tmux (socket \"adhd\"), in a window next to the user's queue. The user watches this window.\nNever start servers, watchers or other long-running commands as background Bash tasks. Put each in its own named pane of this window instead:\n- `{x} tool pane.run '{{\"name\":\"backend\",\"cmd\":\"npm run dev\"}}'` starts (or restarts) a pane; add \"cwd\" for a subfolder\n- `{x} tool pane.up` starts the project's configured default panes{project}\n- `{x} tool pane.list`, `{x} tool pane.logs '{{\"name\":\"backend\"}}'` to read its output, `{x} tool pane.stop '{{\"name\":\"backend\"}}'`\n- `{x} tool project.set_services '{{\"project\":\"…\",\"services\":[{{\"name\":\"…\",\"cmd\":\"…\"}}]}}'` to change the defaults when the user asks."
        );
    }
    t
}

/// The hook session (a tmux or terminal Claude) that is working on the ticket right now, by id.
pub fn ticket_hook_live(conn: &Connection, key: &str) -> Result<Option<String>> {
    Ok(conn
        .query_row(
            "SELECT s.id FROM tickets t JOIN sessions s ON s.id = t.session
             WHERE t.key=? AND s.state IN ('needs','turn','working') AND s.ended IS NULL",
            [key],
            |r| r.get(0),
        )
        .optional()?)
}

/// The session's tmux pane, when it still exists.
pub fn live_pane(conn: &Connection, tmux: &Tmux, sid: &str) -> Option<PaneRef> {
    let pane: Option<String> =
        conn.query_row("SELECT tmux_pane FROM sessions WHERE id=?", [sid], |r| r.get(0)).optional().ok()??;
    let p = PaneRef::parse(&pane?).ok()?;
    tmux.pane_alive(&p).then_some(p)
}

/// Entry point for `adhd hook`: never fails, never blocks a session.
pub fn run_hook(stdin: &str) {
    let result = std::panic::catch_unwind(|| -> Result<String> {
        let h: Value = serde_json::from_str(stdin)?;
        let conn = crate::db::open(&crate::paths::db_path())?;
        handle(&conn, &Tmux::system(), &HookEnv::from_process(), &h)
    });
    match result {
        Ok(Ok(out)) if !out.is_empty() => println!("{out}"),
        Ok(Ok(_)) => {}
        Ok(Err(e)) => eprintln!("adhd hook: {e:#}"),
        Err(_) => eprintln!("adhd hook: panic"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::temp_db;
    use crate::tickets::{create, NewTicket};
    use crate::tmux::testutil::guard;

    fn env() -> HookEnv {
        HookEnv { exe: "adhd".into(), ..Default::default() }
    }

    fn ev(name: &str, extra: Value) -> Value {
        let mut v = json!({"session_id": "s1", "cwd": "/tmp", "hook_event_name": name});
        v.as_object_mut().unwrap().extend(extra.as_object().unwrap().clone());
        v
    }

    fn state(c: &Connection) -> (String, String) {
        c.query_row("SELECT state, state_detail FROM sessions WHERE id='s1'", [], |r| Ok((r.get(0)?, r.get(1)?)))
            .unwrap()
    }

    fn start(c: &Connection, t: &Tmux, e: &HookEnv) -> String {
        handle(c, t, e, &ev("SessionStart", json!({"transcript_path": "/x.jsonl"}))).unwrap()
    }

    #[test]
    fn hooks_of_an_acp_session_are_ignored() {
        let (_d, c) = temp_db();
        let t = Tmux::private("unit");
        let acp = HookEnv { acp: true, ..env() };
        for e in ["SessionStart", "UserPromptSubmit", "Stop", "SessionEnd"] {
            assert_eq!(handle(&c, &t, &acp, &ev(e, json!({"prompt": "x"}))).unwrap(), "", "{e}");
        }
        let n: i64 = c.query_row("SELECT count(*) FROM sessions", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 0, "it never shows up as a tmux session");
        handle(&c, &t, &env(), &ev("UserPromptSubmit", json!({"prompt": "x"}))).unwrap();
        let n: i64 = c.query_row("SELECT count(*) FROM sessions", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 1);
    }

    #[test]
    fn ticket_hook_live_finds_the_working_claude_of_a_ticket() {
        let (_d, c) = temp_db();
        let k = create(&c, NewTicket { repo: "r".into(), title: "t".into(), ..Default::default() }).unwrap();
        assert_eq!(ticket_hook_live(&c, &k).unwrap(), None);
        c.execute("INSERT INTO sessions(id,repo,cwd,state) VALUES('s1','r','/tmp','turn')", []).unwrap();
        c.execute("UPDATE tickets SET session='s1' WHERE key=?", [&k]).unwrap();
        assert_eq!(ticket_hook_live(&c, &k).unwrap().as_deref(), Some("s1"));
        c.execute("UPDATE sessions SET ended='2026-12-02T10:00:00.000Z', state='ended'", []).unwrap();
        assert_eq!(ticket_hook_live(&c, &k).unwrap(), None);
    }

    #[test]
    fn a_session_unknown_to_the_adhd_registers_on_its_next_event() {
        let (_d, c) = temp_db();
        let t = Tmux::private("unit");
        handle(&c, &t, &env(), &ev("UserPromptSubmit", json!({"prompt": "hi", "transcript_path": "/y.jsonl"})))
            .unwrap();
        assert_eq!(state(&c), ("working".into(), "thinking".into()));
        let (cwd, tr): (String, String) = c
            .query_row("SELECT cwd, transcript FROM sessions WHERE id='s1'", [], |r| Ok((r.get(0)?, r.get(1)?)))
            .unwrap();
        assert_eq!((cwd.as_str(), tr.as_str()), ("/tmp", "/y.jsonl"));
        // SessionEnd of an unknown session does not create one
        handle(&c, &t, &env(), &json!({"session_id": "s2", "cwd": "/tmp", "hook_event_name": "SessionEnd"})).unwrap();
        assert_eq!(c.query_row("SELECT count(*) FROM sessions WHERE id='s2'", [], |r| r.get::<_, i64>(0)).unwrap(), 0);
    }

    #[test]
    fn events_drive_the_state() {
        let (_d, c) = temp_db();
        let t = Tmux::private("unit");
        start(&c, &t, &env());
        assert_eq!(state(&c), ("turn".into(), "".into()));
        handle(&c, &t, &env(), &ev("UserPromptSubmit", json!({"prompt": "do it"}))).unwrap();
        assert_eq!(state(&c), ("working".into(), "thinking".into()));
        handle(
            &c,
            &t,
            &env(),
            &ev("PreToolUse", json!({"tool_name": "Bash", "tool_input": {"command": "ls -la\nsecond"}})),
        )
        .unwrap();
        assert_eq!(state(&c), ("working".into(), "Bash ls -la".into()));
        handle(&c, &t, &env(), &ev("Notification", json!({"notification_type": "idle_prompt", "message": "waiting"})))
            .unwrap();
        assert_eq!(state(&c).0, "working", "only permission prompts need the user");
        handle(&c, &t, &env(), &ev("Notification", json!({"message": "Claude needs your permission to use Bash"})))
            .unwrap();
        assert_eq!(state(&c).0, "needs");
        handle(&c, &t, &env(), &ev("PostToolUse", json!({"tool_name": "Bash", "tool_input": {}}))).unwrap();
        assert_eq!(state(&c).0, "working");
        handle(&c, &t, &env(), &ev("Stop", json!({"last_assistant_message": "finished"}))).unwrap();
        assert_eq!(state(&c).0, "turn");
        let (msg, prompt): (String, String) = c
            .query_row("SELECT last_message, last_prompt FROM sessions WHERE id='s1'", [], |r| {
                Ok((r.get(0)?, r.get(1)?))
            })
            .unwrap();
        assert_eq!((msg.as_str(), prompt.as_str()), ("finished", "do it"));
        handle(&c, &t, &env(), &ev("SessionEnd", json!({}))).unwrap();
        assert_eq!(state(&c).0, "ended");
        let ended: Option<String> = c.query_row("SELECT ended FROM sessions WHERE id='s1'", [], |r| r.get(0)).unwrap();
        assert!(ended.is_some());
        let prompts: i64 = c.query_row("SELECT count(*) FROM prompts", [], |r| r.get(0)).unwrap();
        assert_eq!(prompts, 1);
    }

    #[test]
    fn ask_user_question_needs_you_with_the_questions_as_message() {
        let (_d, c) = temp_db();
        let t = Tmux::private("unit");
        start(&c, &t, &env());
        let input = json!({"questions": [{"question": "Which db?"}, {"question": "Which port?"}]});
        handle(&c, &t, &env(), &ev("PreToolUse", json!({"tool_name": "AskUserQuestion", "tool_input": input})))
            .unwrap();
        assert_eq!(state(&c), ("needs".into(), "asks a question".into()));
        let msg: String = c.query_row("SELECT last_message FROM sessions WHERE id='s1'", [], |r| r.get(0)).unwrap();
        assert_eq!(msg, "Which db?\nWhich port?");
        handle(&c, &t, &env(), &ev("PostToolUse", json!({"tool_name": "AskUserQuestion", "tool_input": input})))
            .unwrap();
        assert_eq!(state(&c).0, "working");
    }

    #[test]
    fn trail_keeps_the_last_five_calls() {
        let (_d, c) = temp_db();
        let t = Tmux::private("unit");
        start(&c, &t, &env());
        for i in 0..8 {
            handle(
                &c,
                &t,
                &env(),
                &ev("PreToolUse", json!({"tool_name": "Read", "tool_input": {"file_path": format!("/a/f{i}.rs")}})),
            )
            .unwrap();
        }
        let trail: String = c.query_row("SELECT trail FROM sessions WHERE id='s1'", [], |r| r.get(0)).unwrap();
        let v: Vec<Value> = serde_json::from_str(&trail).unwrap();
        assert_eq!(v.len(), 5);
        assert_eq!(v[0]["what"], "Read f3.rs");
        assert_eq!(v[4]["what"], "Read f7.rs");
    }

    #[test]
    fn stop_falls_back_to_the_transcript() {
        let (d, c) = temp_db();
        let t = Tmux::private("unit");
        start(&c, &t, &env());
        let path = d.path().join("t.jsonl");
        let lines = [
            json!({"message": {"role": "assistant", "content": [{"type": "text", "text": "older answer"}]}}),
            json!({"message": {"role": "user", "content": [{"type": "text", "text": "q"}]}}),
            json!({"message": {"role": "assistant", "content": [{"type": "text", "text": "final answer"}, {"type": "tool_use", "name": "Bash", "input": {}}]}}),
        ];
        std::fs::write(&path, lines.iter().map(|l| l.to_string()).collect::<Vec<_>>().join("\n")).unwrap();
        handle(&c, &t, &env(), &ev("Stop", json!({"transcript_path": path}))).unwrap();
        let msg: String = c.query_row("SELECT last_message FROM sessions WHERE id='s1'", [], |r| r.get(0)).unwrap();
        assert_eq!(msg, "final answer");

        // an open AskUserQuestion as the last entry counts as the message
        let ask = json!({"message": {"role": "assistant", "content": [{"type": "tool_use", "name": "AskUserQuestion", "input": {"questions": [{"question": "Sure?"}]}}]}});
        std::fs::write(&path, format!("{}\n{}", lines[0], ask)).unwrap();
        assert_eq!(last_assistant_text(path.to_str().unwrap()).as_deref(), Some("Sure?"));
        assert_eq!(last_assistant_text("/no/such/file"), None);
    }

    #[test]
    fn session_start_claims_ticket_and_context_depends_on_project_and_tmux() {
        let (_d, c) = temp_db();
        let t = Tmux::private("unit");
        let plain = create(
            &c,
            NewTicket { repo: "r".into(), title: "plain".into(), body: "details".into(), ..Default::default() },
        )
        .unwrap();
        let proj = create(
            &c,
            NewTicket {
                repo: "r".into(),
                title: "in project".into(),
                project: Some("Alpha".into()),
                ..Default::default()
            },
        )
        .unwrap();

        // no ticket, outside ADHDev: just the tracker paragraph
        let out = start(&c, &t, &env());
        assert!(out.contains("Session id: s1") && out.contains("adhd ready"));
        assert!(
            !out.contains("belongs to ADHDev project") && out.contains("project.create") && !out.contains("named pane")
        );
        assert!(!out.contains("How work is done"), "an unknown repo gets only the tracker text");

        // ticket without a project
        let e = HookEnv { tk_issue: Some(plain.clone()), ..env() };
        let out = start(&c, &t, &e);
        assert!(out.contains(&format!("started for ticket {plain}")) && out.contains("details"));
        assert!(!out.contains("ADHDev project"));
        let tk = tickets::get(&c, &plain).unwrap();
        assert_eq!((tk.status.as_str(), tk.session.as_deref()), ("doing", Some("s1")));

        // ticket with a project, on ADHDev's tmux
        let sock = format!("/tmp/tmux-501/{},123,0", t.adhd_sock);
        let e = HookEnv { tk_issue: Some(proj.clone()), tmux: Some(sock), tmux_pane: Some("%7".into()), ..env() };
        let out = start(&c, &t, &e);
        assert!(out.contains("ADHDev project \"Alpha\"") && out.contains(&format!("tracked as ticket {proj}")));
        assert!(!out.contains("When the user mentions an ambition") && out.contains("How work is done here"));
        assert!(out.contains("Never start servers") && out.contains("pane.run") && out.contains("(project Alpha)"));
        let pane: String = c.query_row("SELECT tmux_pane FROM sessions WHERE id='s1'", [], |r| r.get(0)).unwrap();
        assert_eq!(pane, "adhd:%7");

        // the user's default tmux gets a bare pane id and no adhd paragraph
        let e = HookEnv { tmux: Some("/tmp/tmux-501/default,1,0".into()), tmux_pane: Some("%2".into()), ..env() };
        let out = start(&c, &t, &e);
        assert!(!out.contains("Never start servers"));
        let pane: String = c.query_row("SELECT tmux_pane FROM sessions WHERE id='s1'", [], |r| r.get(0)).unwrap();
        assert_eq!(pane, "%2");
    }

    #[test]
    fn a_session_in_a_known_repo_without_a_ticket_files_one_without_asking() {
        let (_d, c) = temp_db();
        let t = Tmux::private("unit");
        crate::projects::create(&c, "Home", Some("tmp")).unwrap(); // the hook's cwd is /tmp
        let out = start(&c, &t, &env());
        assert!(out.contains("file it right away without asking") && !out.contains("tracked as ticket"));
        assert!(out.contains("\"project\":\"Home\",\"title\":\"…\",\"body\":\"…\",\"session\":\"s1\""));
        assert!(
            out.contains("claim KEY --session s1")
                && out.contains("Tracking this as KEY ‘title’.")
                && !out.contains("Track this as")
        );
    }

    fn fixture(c: &Connection, mode: Option<&str>, after: Option<&str>) -> tickets::Ticket {
        let k = create(
            c,
            NewTicket { repo: "r".into(), title: "t".into(), project: Some("P".into()), ..Default::default() },
        )
        .unwrap();
        crate::projects::set_ship(c, "P", mode, after).unwrap();
        tickets::get(c, &k).unwrap()
    }

    #[test]
    fn workflow_text_for_a_local_project_with_an_after_ship_command() {
        let (_d, c) = temp_db();
        let tk = fixture(&c, None, Some("./install.sh"));
        let got = workflow_text(&c, "adhd", Some("s1"), "P", Some(&tk)).unwrap();
        assert_eq!(got, include_str!("../tests/workflow_local.txt").trim_end_matches('\n').replace("KEY", &tk.key));
    }

    #[test]
    fn workflow_text_for_a_pr_project_leaves_the_ticket_open() {
        let (_d, c) = temp_db();
        let tk = fixture(&c, Some("pr"), Some("./install.sh"));
        let got = workflow_text(&c, "adhd", None, "P", Some(&tk)).unwrap();
        assert_eq!(got, include_str!("../tests/workflow_pr.txt").trim_end_matches('\n').replace("KEY", &tk.key));
        assert!(!got.contains("--session") && !got.contains("install.sh") && !got.contains("adhd close"));
    }

    #[test]
    fn repeated_session_start_keeps_head_and_does_not_reclaim() {
        let (_d, c) = temp_db();
        let t = Tmux::private("unit");
        let k = create(&c, NewTicket { repo: "r".into(), title: "x".into(), ..Default::default() }).unwrap();
        let e = HookEnv { tk_issue: Some(k.clone()), ..env() };
        start(&c, &t, &e);
        start(&c, &t, &e);
        let claims = tickets::events(&c, &k).unwrap().iter().filter(|e| e["kind"] == "claimed").count();
        assert_eq!(claims, 1);
    }

    #[test]
    fn hook_mirrors_state_onto_the_adhd_pane() {
        let Some(g) = guard() else { return };
        let t = &g.0;
        let (_d, c) = temp_db();
        crate::panes::adhd_window(t, "W", "/tmp", &[], "cat").unwrap();
        let id = t.run(crate::tmux::Server::Adhd, &["list-panes", "-t", "=adhd:W", "-F", "#{pane_id}"]).unwrap();
        let e = HookEnv { tmux: Some(format!("/x/{},1,0", t.adhd_sock)), tmux_pane: Some(id.clone()), ..env() };
        start(&c, t, &e);
        let opt = || t.run(crate::tmux::Server::Adhd, &["display", "-p", "-t", &id, "#{@tk_state}"]).unwrap();
        assert_eq!(opt(), "turn");
        handle(&c, t, &e, &ev("UserPromptSubmit", json!({"prompt": "x"}))).unwrap();
        assert_eq!(opt(), "working");
        handle(&c, t, &e, &ev("Notification", json!({"notification_type": "permission_prompt", "message": "perm"})))
            .unwrap();
        assert_eq!(opt(), "needs");
    }

    #[test]
    fn hook_input_without_session_is_ignored() {
        let (_d, c) = temp_db();
        let t = Tmux::private("unit");
        assert_eq!(handle(&c, &t, &env(), &json!({"hook_event_name": "Stop"})).unwrap(), "");
        let n: i64 = c.query_row("SELECT count(*) FROM sessions", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 0);
    }
}
