//! Claude sessions hosted by the daemon over the Agent Client Protocol: one `claude-agent-acp` process per ticket
//! (or per quest giver), spoken to in JSON-RPC on its stdio. The fold of what it says lives in `view`, the
//! framing in `proto`, the fights that group the sessions in `fights`.
pub mod fights;
pub mod proto;
pub mod view;

#[cfg(test)]
pub mod fake;

use crate::ctx::Ctx;
use crate::util::{iso_from_ms, Conflict, NotFound};
use crate::{focus, sessions, settings, tickets};
use anyhow::{anyhow, bail, Context, Result};
use proto::{Msg, Rpc, REQUEST_TIMEOUT};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::Path;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncWrite};
use tokio::process::{Child, Command};
use view::{State, View};

/// Sessions of the quest giver live under `quest:<project>`, a namespace ticket keys never use.
pub const QUEST_PREFIX: &str = "quest:";
/// Sessions of automatic ladder runs live under `auto:<ticket>` (see `crate::auto`).
pub const AUTO_PREFIX: &str = "auto:";

const THREAD_DEFAULT: usize = 50;
const THREAD_MAX: usize = 200;

pub(crate) fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

/// What the daemon talks to: the agent's stdout and stdin, and the process behind them when there is one.
pub struct Transport {
    pub read: Box<dyn AsyncRead + Send + Unpin>,
    pub write: Box<dyn AsyncWrite + Send + Unpin>,
    pub child: Option<Child>,
}

/// Starts an agent in a directory for a session key. Production spawns `acp_bin`; tests hand out in-process fakes.
pub type Spawn = Arc<dyn Fn(&Path, &str) -> Result<Transport> + Send + Sync>;

/// The configured agent binary, or `claude-agent-acp` from PATH when none was resolved.
fn agent_bin(conn: &Connection) -> String {
    settings::get(conn, "acp_bin")
        .ok()
        .and_then(|v| v.as_str().map(String::from))
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "claude-agent-acp".into())
}

pub fn real_spawn(ctx: Ctx) -> Spawn {
    Arc::new(move |cwd, key| {
        let bin = agent_bin(&ctx.db()?);
        if !cwd.is_dir() {
            bail!("the working directory {} does not exist", cwd.display());
        }
        let mut child = Command::new(&bin)
            .current_dir(cwd)
            .env("ADHD_ACP", "1") // its hooks must not register it as a tmux session
            .stdin(std::process::Stdio::piped())
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::piped())
            .kill_on_drop(true)
            .spawn()
            .map_err(|e| anyhow!("cannot start {bin}: {e} (`adhd install` finds claude-agent-acp)"))?;
        let (stdin, stdout, stderr) = (child.stdin.take(), child.stdout.take(), child.stderr.take());
        let (Some(stdin), Some(stdout), Some(stderr)) = (stdin, stdout, stderr) else { bail!("no stdio for {bin}") };
        let key = key.to_string();
        tokio::spawn(async move {
            let mut lines = tokio::io::BufReader::new(stderr).lines();
            while let Ok(Some(l)) = lines.next_line().await {
                eprintln!("[acp {key}] {l}");
            }
        });
        Ok(Transport { read: Box::new(stdout), write: Box::new(stdin), child: Some(child) })
    })
}

/// Whether the configured agent binary can run: `{bin, usable}` for `/api/health` and `daemon status`.
pub fn agent_status(conn: &Connection) -> Value {
    use std::os::unix::fs::PermissionsExt;
    let bin = settings::get(conn, "acp_bin").ok().and_then(|v| v.as_str().map(String::from)).unwrap_or_default();
    let usable =
        !bin.is_empty() && std::fs::metadata(&bin).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0);
    json!({"bin": Some(bin).filter(|b| !b.is_empty()), "usable": usable})
}

/// A live ACP session of the ticket, per the database (so other processes see it too).
pub fn is_live(conn: &Connection, key: &str) -> bool {
    conn.query_row("SELECT 1 FROM acp_sessions WHERE key=? AND ended IS NULL", [key], |_| Ok(())).is_ok()
}

/// Records a combo signal for `boss` on the running round, when it is in the lineup. Never fails the caller.
pub(crate) fn emit(ctx: &Ctx, boss: &str, kind: &str, value: Option<&str>) {
    let r = ctx.db().and_then(|c| focus::signal_boss(&c, ctx.now(), kind, boss, value));
    if let Err(e) = r {
        eprintln!("acp: signal {kind} for {boss}: {e:#}");
    }
}

/// Puts the ticket's phase changes in a session's `log` as `{role:"phase", text:"plan>build", at, xp}` lines, in time
/// order. They come from the events (the CLI, which Claude calls, has no access to the daemon's session), and `xp` is
/// what that move paid (0 for a backward move or a phase already paid before). A first phase (from none) is no line.
fn add_phase_lines(conn: &Connection, key: &str, j: &mut Value) -> Result<()> {
    let mut lines = vec![];
    for e in tickets::events(conn, key)?.iter().filter(|e| e["kind"] == "phase") {
        let (Some(text), Some(at)) = (e["text"].as_str(), e["at"].as_str()) else { continue };
        let Some((from, to)) = text.split_once(" → ").filter(|(f, t)| *f != "none" && *t != "none") else { continue };
        let xp: i64 = conn.query_row(
            "SELECT COALESCE(SUM(amount),0) FROM xp WHERE ref=? AND at >= ?",
            params![format!("phase:{key}:{to}"), at],
            |r| r.get(0),
        )?;
        lines.push(json!({"role": "phase", "text": format!("{from}>{to}"), "at": at, "xp": xp}));
    }
    if let Some(log) = j["log"].as_array_mut().filter(|_| !lines.is_empty()) {
        log.extend(lines);
        log.sort_by(|a, b| a["at"].as_str().cmp(&b["at"].as_str()));
    }
    Ok(())
}

/// Runs a future to completion from a tool, which is synchronous but called from a blocking thread of the daemon.
pub(crate) fn block_on<F: std::future::Future>(f: F) -> Result<F::Output> {
    let h = tokio::runtime::Handle::try_current().map_err(|_| anyhow!("Claude sessions run in ADHDev daemon"))?;
    Ok(h.block_on(f))
}

/// Tokens in a session's context from its transcript (`<claude dir>/projects/*/<session>.jsonl`), read from its tail.
fn transcript_estimate(ctx: &Ctx, sid: &str) -> Option<u64> {
    use std::io::{Read, Seek, SeekFrom};
    let root = ctx.claude_settings.parent()?.join("projects");
    let path =
        std::fs::read_dir(root).ok()?.flatten().map(|d| d.path().join(format!("{sid}.jsonl"))).find(|p| p.exists())?;
    let mut f = std::fs::File::open(path).ok()?;
    let len = f.metadata().ok()?.len();
    f.seek(SeekFrom::Start(len.saturating_sub(512 * 1024))).ok()?;
    let mut raw = Vec::new();
    f.read_to_end(&mut raw).ok()?;
    view::transcript_tokens(&String::from_utf8_lossy(&raw)) // the seek may land mid-character
}

pub struct Session {
    pub key: String,
    ctx: Ctx,
    rpc: Arc<Rpc>,
    view: Mutex<View>,
    child: Mutex<Option<Child>>,
    reader: Mutex<Option<tokio::task::JoinHandle<()>>>,
    /// Bumped on every change of the view and once a turn is stored; `Hub::wait_turn` sleeps on it.
    tick: tokio::sync::watch::Sender<u64>,
}

impl Session {
    fn bump(&self) {
        self.tick.send_modify(|n| *n += 1);
    }

    fn at(&self) -> String {
        iso_from_ms(self.ctx.now())
    }

    /// The ticket this session fights, which the combo signals are about. The quest giver has none.
    fn boss(&self) -> Option<&str> {
        Some(self.key.as_str()).filter(|k| !k.starts_with(QUEST_PREFIX) && !k.starts_with(AUTO_PREFIX))
    }

    fn state(&self) -> State {
        lock(&self.view).state
    }

    pub fn json(&self) -> Value {
        let mut j = lock(&self.view).json();
        j["key"] = json!(self.key);
        j
    }

    pub fn summary(&self) -> Value {
        lock(&self.view).summary()
    }

    /// Changes the view and tells the round when the boss starts or stops waiting on the user. A `wait` is only
    /// sent for a turn ending or a permission asked, never for the handshake (see `Session::ready`).
    fn mutate<T>(&self, f: impl FnOnce(&mut View) -> T) -> T {
        let (out, before, after) = {
            let mut v = lock(&self.view);
            let before = v.state;
            let out = f(&mut v);
            (out, before, v.state)
        };
        self.bump();
        if let Some(boss) = self.boss() {
            if !before.waiting() && after.waiting() {
                emit(&self.ctx, boss, "wait", None);
            } else if before.waiting() && after == State::Ended {
                emit(&self.ctx, boss, "unwait", None);
            }
        }
        out
    }

    fn handle(&self, m: Msg) -> Option<Value> {
        let at = self.at();
        match m {
            Msg::Notification { method, params } if method == "session/update" => {
                let done = self.mutate(|v| v.update(&params["update"], &at));
                if let (Some(boss), true) = (self.boss(), done > 0) {
                    emit(&self.ctx, boss, "tool", Some(&done.to_string()));
                }
                None
            }
            Msg::Request { id, method, params } if method == "session/request_permission" => {
                self.mutate(|v| v.ask(id, &params, &at));
                None
            }
            Msg::Request { id, .. } => Some(
                json!({"jsonrpc": "2.0", "id": id, "error": {"code": -32601, "message": "not supported by ADHDev"}}),
            ),
            Msg::Notification { .. } => None,
        }
    }

    /// The agent's output ended: it exited, or was killed.
    fn exited(&self) {
        self.rpc.fail_all("agent exited");
        let at = self.at();
        self.mutate(|v| v.end(Some("agent exited".into()), &at));
        self.persist_turn();
        self.persist_ended();
        if lock(&self.view).error.is_some() {
            eprintln!("acp: {} agent exited", self.key);
        }
    }

    fn persist_ended(&self) {
        let r = self.ctx.db().and_then(|c| {
            c.execute("UPDATE acp_sessions SET ended=? WHERE key=? AND ended IS NULL", params![self.at(), self.key])?;
            Ok(())
        });
        if let Err(e) = r {
            eprintln!("acp: {}: {e:#}", self.key);
        }
    }

    /// Stores the turn that just ended (or was cut short). The record is taken under the lock, the insert runs
    /// outside it; a failure is logged and never reaches the user.
    fn persist_turn(&self) {
        self.store_turn();
        self.bump();
    }

    fn store_turn(&self) {
        let (rec, sid, cwd) = {
            let mut v = lock(&self.view);
            (v.turn_record(&self.at()), v.session_id.clone(), v.cwd.clone())
        };
        let Some(t) = rec else { return };
        let head_after = crate::route::head(&cwd);
        let dirty = head_after.is_some().then(|| json!(crate::route::dirty(&cwd)).to_string());
        let r = self.ctx.db().and_then(|c| {
            c.execute(
                "INSERT INTO acp_turns(key, session, kind, started, ended, prompt, reply, tools, stop_reason, error, shown, head_before, head_after, dirty)
                 VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                params![
                    self.key,
                    sid,
                    t.kind,
                    t.started,
                    t.ended,
                    t.prompt,
                    t.reply,
                    t.tools.to_string(),
                    t.stop_reason,
                    t.error,
                    t.shown,
                    t.head_before,
                    head_after,
                    dirty
                ],
            )?;
            // Claude's `note:` lines become suggested notes; they never fail the turn
            let turn = c.last_insert_rowid();
            if let Some(ch) = view::changes(&t.reply) {
                if let Err(e) = crate::notes::suggest(&c, &self.key, turn, &ch.notes) {
                    eprintln!("acp: {} notes: {e:#}", self.key);
                }
            }
            Ok(())
        });
        if let Err(e) = r {
            eprintln!("acp: {} turn: {e:#}", self.key);
        }
    }

    fn kill(&self) {
        if let Some(h) = lock(&self.reader).take() {
            h.abort();
        }
        if let Some(mut c) = lock(&self.child).take() {
            let _ = c.start_kill();
        }
        self.rpc.fail_all("agent exited");
    }

    /// A user turn (or the seed): returns at once, the agent's answer ends it in the background.
    fn begin(self: &Arc<Self>, text: String, seed: bool, shown: Option<String>) -> Result<()> {
        let at = self.at();
        let head = crate::route::head(&lock(&self.view).cwd);
        let sid = self.mutate(|v| {
            v.begin_turn(&text, seed, &at).map(|()| {
                v.show(shown);
                v.set_head_before(head);
                v.session_id.clone()
            })
        })?;
        let s = self.clone();
        tokio::spawn(async move {
            let r = s
                .rpc
                .request("session/prompt", json!({"sessionId": sid, "prompt": [{"type": "text", "text": text}]}), None)
                .await;
            let r = r.map(|v| v["stopReason"].as_str().map(String::from)).map_err(|e| e.to_string());
            let at = s.at();
            s.mutate(|v| v.end_turn(r, &at));
            s.persist_turn();
            // the agent sends no usage_update on some versions: fall back to its transcript, once per turn
            let (sid, known) = {
                let v = lock(&s.view);
                (v.session_id.clone(), v.context.is_some_and(|c| !c.estimated))
            };
            if let (Some(sid), false) = (sid, known) {
                if let Some(n) = transcript_estimate(&s.ctx, &sid) {
                    lock(&s.view).estimate_context(n);
                }
            }
        });
        Ok(())
    }
}

#[derive(Default)]
pub struct StartArgs {
    /// The first turn; a fresh ticket session defaults to the ticket itself.
    pub prompt: Option<String>,
    /// Round length for the quest giver's prompt.
    pub minutes: Option<f64>,
    /// Only bring back a session that existed (prompt and permission after a restart).
    pub resume_only: bool,
    /// What this round should go after; listed at the end of a ticket session's default first turn.
    pub focus: Vec<String>,
    /// What the user sees of the first turn when it differs from `prompt`.
    pub shown: Option<String>,
    /// `prompt` is ADHDev's text, not the user's: it is stored as a briefing (Clean shows only `shown`).
    pub briefing: bool,
}

struct Prepared {
    cwd: String,
    system: String,
    seed: Option<String>,
    shown: Option<String>,
    kind: &'static str,
    stored: Option<String>,
}

pub struct Hub {
    ctx: Ctx,
    spawn: Spawn,
    sessions: Mutex<HashMap<String, Arc<Session>>>,
    // ponytail: one launch at a time; a hung handshake (30 s at most) delays other starts. Per-key if it matters.
    launch: tokio::sync::Mutex<()>,
    /// The automatic runs by ticket key (see `crate::auto`).
    pub auto: Mutex<HashMap<String, Arc<crate::auto::Run>>>,
}

impl Hub {
    /// The hub of a daemon; tools reach it through `ctx.hub()`.
    pub fn new(ctx: Ctx, spawn: Spawn) -> Arc<Self> {
        let hub = Arc::new(Hub {
            ctx: ctx.clone(),
            spawn,
            sessions: Mutex::new(HashMap::new()),
            launch: tokio::sync::Mutex::new(()),
            auto: Mutex::new(HashMap::new()),
        });
        *lock(&ctx.acp) = Arc::downgrade(&hub);
        hub
    }

    /// After a daemon restart no agent runs, whatever the database says: sessions show as ended until acted on.
    pub fn recover(&self) -> Result<()> {
        self.ctx.db()?.execute("UPDATE acp_sessions SET ended=? WHERE ended IS NULL", [iso_from_ms(self.ctx.now())])?;
        Ok(())
    }

    pub fn get(&self, key: &str) -> Option<Arc<Session>> {
        lock(&self.sessions).get(key).cloned()
    }

    fn live(&self, key: &str) -> Option<Arc<Session>> {
        self.get(key).filter(|s| s.state() != State::Ended)
    }

    pub fn is_live(&self, key: &str) -> bool {
        self.live(key).is_some()
    }

    fn prepare(&self, key: &str, a: &StartArgs) -> Result<Prepared> {
        let conn = self.ctx.db()?;
        let stored: Option<(Option<String>, String)> = conn
            .query_row("SELECT session_id, cwd FROM acp_sessions WHERE key=?", [key], |r| Ok((r.get(0)?, r.get(1)?)))
            .optional()?;
        if stored.is_none() && a.resume_only {
            bail!(NotFound(format!("no ACP session for {key}")));
        }
        let stored_id = stored.and_then(|(id, _)| id);
        let home = || crate::paths::home().to_string_lossy().into_owned();
        if let Some(project) = key.strip_prefix(QUEST_PREFIX) {
            let repo: Option<String> = conn
                .query_row(
                    "SELECT COALESCE(repo, (SELECT repo FROM tickets WHERE project=?1 ORDER BY updated DESC LIMIT 1)) FROM projects WHERE name=?1",
                    [project],
                    |r| r.get(0),
                )
                .optional()?
                .flatten();
            let cwd = repo.and_then(|r| tickets::repo_path(&conn, &r).ok().flatten()).unwrap_or_else(home);
            let system = view::quest_giver_prompt(a.minutes.unwrap_or(25.0));
            return Ok(Prepared {
                cwd,
                system,
                seed: a.prompt.clone(),
                shown: a.shown.clone(),
                kind: "quest",
                stored: stored_id,
            });
        }
        if let Some(ticket) = key.strip_prefix(AUTO_PREFIX) {
            let t = tickets::get(&conn, ticket)?;
            let cwd = tickets::repo_path(&conn, &t.repo)?.ok_or_else(|| anyhow!("repo {} has no path", t.repo))?;
            let system = view::auto_prompt(ticket, &t.title);
            return Ok(Prepared {
                cwd,
                system,
                seed: a.prompt.clone(),
                shown: a.shown.clone(),
                kind: "auto",
                stored: stored_id,
            });
        }
        let t = tickets::get(&conn, key)?;
        if let Some(sid) = sessions::ticket_hook_live(&conn, key)? {
            bail!(Conflict(format!(
                "{key} already has a Claude session running in tmux ({sid}); finish or stop it before starting one here"
            )));
        }
        let cwd = tickets::repo_path(&conn, &t.repo)?.unwrap_or_else(home);
        let mut shown = a.shown.clone();
        let seed = a.prompt.clone().or_else(|| {
            let mut s = format!("Ticket {key}: {}\n\n{}", t.title, t.body);
            if !a.focus.is_empty() {
                s.push_str("\n\nThis round, go after:");
                a.focus.iter().for_each(|f| s.push_str(&format!("\n- {f}")));
            }
            shown = Some(t.body.trim().to_string()).filter(|b| !b.is_empty());
            stored_id.is_none().then_some(s)
        });
        let workflow = match sessions::project_of(&conn, Some(&t), &t.repo)? {
            Some(p) => sessions::workflow_text(&conn, &self.ctx.exe, None, &p, Some(&t))?,
            None => String::new(),
        };
        Ok(Prepared {
            cwd,
            system: view::system_prompt(key, &t.title, &t.body, &workflow),
            seed,
            shown,
            kind: "ticket",
            stored: stored_id,
        })
    }

    /// Starts (or, when a session id is stored, resumes) the agent. Returns the session and whether it took
    /// `args.prompt` as its first turn.
    async fn launch(&self, key: &str, a: &StartArgs) -> Result<(Arc<Session>, bool)> {
        let _one_at_a_time = self.launch.lock().await;
        if let Some(s) = self.live(key) {
            return Ok((s, false));
        }
        let p = self.prepare(key, a)?;
        let now = iso_from_ms(self.ctx.now());
        // the row exists before the handshake so a tmux start cannot slip in meanwhile
        self.ctx.db()?.execute(
            "INSERT INTO acp_sessions(key, session_id, cwd, kind, started, ended) VALUES(?,NULL,?,?,?,NULL)
             ON CONFLICT(key) DO UPDATE SET cwd=excluded.cwd, kind=excluded.kind, started=excluded.started, ended=NULL",
            params![key, p.cwd, p.kind, now],
        )?;
        match self.connect(key, &p).await {
            Ok(s) => {
                let first = p.seed.clone();
                let took = a.prompt.is_some() && first.is_some();
                if let Some(text) = first {
                    s.begin(text, !took || a.briefing, p.shown.clone())?;
                }
                Ok((s, took))
            }
            Err(e) => {
                if let Ok(c) = self.ctx.db() {
                    let _ = c.execute("DELETE FROM acp_sessions WHERE key=? AND session_id IS NULL", [key]);
                    let _ =
                        c.execute("UPDATE acp_sessions SET ended=? WHERE key=? AND ended IS NULL", params![now, key]);
                }
                Err(e)
            }
        }
    }

    async fn connect(&self, key: &str, p: &Prepared) -> Result<Arc<Session>> {
        let t = (self.spawn)(Path::new(&p.cwd), key)?;
        let rpc = Rpc::new(t.write);
        let s = Arc::new(Session {
            key: key.into(),
            ctx: self.ctx.clone(),
            rpc: rpc.clone(),
            view: Mutex::new(View::new(&p.cwd)),
            child: Mutex::new(t.child),
            reader: Mutex::new(None),
            tick: tokio::sync::watch::channel(0).0,
        });
        let reader = tokio::spawn({
            let s = s.clone();
            async move {
                rpc.run_reader(t.read, |m| s.handle(m)).await;
                s.exited();
            }
        });
        *lock(&s.reader) = Some(reader);
        lock(&self.sessions).insert(key.into(), s.clone());
        match self.handshake(&s, p).await {
            Ok(sid) => {
                lock(&s.view).ready(sid.clone());
                let conn = self.ctx.db()?;
                conn.execute("UPDATE acp_sessions SET session_id=? WHERE key=?", params![sid, key])?;
                // a boss that joined solo and gets a session later is a Claude boss from now on
                conn.execute("UPDATE bosses SET agent=1 WHERE ticket=?", [key])?;
                if p.kind == "ticket" {
                    let what = if p.stored.is_some() { "restarted" } else { "dispatched" };
                    tickets::event(&conn, key, None, what, "acp session")?;
                }
                Ok(s)
            }
            Err(e) => {
                lock(&self.sessions).remove(key);
                s.kill();
                Err(e)
            }
        }
    }

    async fn handshake(&self, s: &Arc<Session>, p: &Prepared) -> Result<String> {
        let init = s
            .rpc
            .request(
                "initialize",
                json!({"protocolVersion": 1, "clientCapabilities": {"fs": {"readTextFile": false, "writeTextFile": false}, "terminal": false}}),
                Some(REQUEST_TIMEOUT),
            )
            .await
            .context("initialize")?;
        let can_load = init["agentCapabilities"]["loadSession"].as_bool() == Some(true);
        let params = |extra: Value| {
            let mut v = json!({
                "cwd": p.cwd, "mcpServers": [],
                "systemPrompt": {"mode": "append", "content": [{"type": "text", "text": p.system}]},
            });
            v.as_object_mut().into_iter().for_each(|o| o.extend(extra.as_object().cloned().unwrap_or_default()));
            v
        };
        if let Some(id) = &p.stored {
            let why = if can_load {
                lock(&s.view).replaying = true; // the agent replays the old conversation: not new output
                let r = s.rpc.request("session/load", params(json!({"sessionId": id})), Some(REQUEST_TIMEOUT)).await;
                lock(&s.view).replaying = false;
                match r {
                    Ok(_) => return Ok(id.clone()),
                    Err(e) => format!("{e:#}"),
                }
            } else {
                "the agent cannot load sessions".into()
            };
            let at = s.at();
            lock(&s.view).note(
                "note",
                &format!("previous session could not be resumed ({why}); started a new one"),
                &at,
            );
        }
        let r = s.rpc.request("session/new", params(json!({})), Some(REQUEST_TIMEOUT)).await.context("session/new")?;
        Ok(r["sessionId"].as_str().ok_or_else(|| anyhow!("session/new without sessionId"))?.to_string())
    }

    /// Starts the session for `key` and sends its first turn, resuming a stored one after a restart. Idempotent
    /// while the agent runs (a given prompt is then sent as a turn).
    pub async fn start(&self, key: &str, args: StartArgs) -> Result<Value> {
        if let Some(s) = self.live(key) {
            return match args.prompt {
                Some(text) => self.prompt_shown(key, &text, args.shown.clone()).await,
                None => Ok(s.json()),
            };
        }
        let (s, took) = self.launch(key, &args).await?;
        match args.prompt {
            Some(text) if !took => self.prompt_shown(key, &text, args.shown.clone()).await,
            _ => Ok(s.json()),
        }
    }

    /// The running session, or the stored one brought back (lazy resume after a daemon restart).
    pub async fn ensure(&self, key: &str) -> Result<Arc<Session>> {
        match self.live(key) {
            Some(s) => Ok(s),
            None => Ok(self.launch(key, &StartArgs { resume_only: true, ..Default::default() }).await?.0),
        }
    }

    fn mate_working(&self, key: &str) -> bool {
        let Ok(conn) = self.ctx.db() else { return false };
        let mates = crate::db::rows(
            &conn,
            "SELECT b2.ticket FROM bosses b1 JOIN bosses b2 ON b1.fight=b2.fight AND b2.ticket<>b1.ticket WHERE b1.ticket=?",
            [key],
        )
        .unwrap_or_default();
        mates
            .iter()
            .any(|m| m["ticket"].as_str().and_then(|k| self.get(k)).is_some_and(|s| s.state() == State::Working))
    }

    /// A user turn. 409 while one runs.
    pub async fn prompt(&self, key: &str, text: &str) -> Result<Value> {
        self.prompt_shown(key, text, None).await
    }

    /// A user turn whose `text` carries ADHDev's briefing: the thread shows `shown` (what the user typed) instead.
    pub async fn prompt_shown(&self, key: &str, text: &str, shown: Option<String>) -> Result<Value> {
        if text.trim().is_empty() {
            bail!("text required");
        }
        let s = self.ensure(key).await?;
        let juggle = self.mate_working(key);
        let said = shown.clone().unwrap_or_else(|| text.to_string());
        s.begin(text.to_string(), false, shown)?;
        if let Some(boss) = s.boss() {
            emit(&self.ctx, boss, "prompt", Some(&said));
            if juggle {
                emit(&self.ctx, boss, "juggle", None);
            }
        }
        Ok(s.json())
    }

    /// Waits for the turn after turn id `since` of `key` to be stored and returns its row
    /// `{id, reply, tools, stop_reason, error}`. A pending permission goes to `decide` (given the tool call):
    /// when it says yes the request is answered with its `allow_once` option, otherwise it stays pending for
    /// the user. Fails when the session ends without a turn. Sleeps on the session's change signal.
    pub async fn wait_turn(&self, key: &str, since: i64, decide: &(dyn Fn(&Value) -> bool + Sync)) -> Result<Value> {
        let s = self.get(key).ok_or_else(|| NotFound(format!("no ACP session for {key}")))?;
        let mut rx = s.tick.subscribe();
        loop {
            let row = {
                let conn = self.ctx.db()?; // not held across an await: a connection is not Send
                crate::db::rows(
                    &conn,
                    "SELECT id, reply, tools, stop_reason, error FROM acp_turns WHERE key=? AND id>? ORDER BY id DESC LIMIT 1",
                    params![key, since],
                )?
            };
            if let Some(mut t) = row.into_iter().next() {
                t["tools"] = t["tools"].as_str().and_then(|x| serde_json::from_str(x).ok()).unwrap_or(json!([]));
                return Ok(t);
            }
            let pending = lock(&s.view).permission_call();
            if let Some((call, Some(once))) = pending {
                if decide(&call) {
                    self.permission(key, &once).await?;
                    continue;
                }
            }
            if s.state() == State::Ended {
                bail!("the session ended: {}", lock(&s.view).error.clone().unwrap_or_default());
            }
            if rx.changed().await.is_err() {
                bail!("the session is gone");
            }
        }
    }

    /// The newest stored turn id of a session, 0 when it has none.
    pub fn last_turn(&self, key: &str) -> Result<i64> {
        Ok(self.ctx.db()?.query_row("SELECT COALESCE(MAX(id),0) FROM acp_turns WHERE key=?", [key], |r| r.get(0))?)
    }

    /// Answers the pending permission request with one of its options.
    pub async fn permission(&self, key: &str, option_id: &str) -> Result<Value> {
        let s = self.ensure(key).await?;
        let at = s.at();
        let id = s.mutate(|v| v.answer(option_id, &at))?;
        s.rpc.reply(id, json!({"outcome": {"outcome": "selected", "optionId": option_id}})).await?;
        if let Some(boss) = s.boss() {
            emit(&self.ctx, boss, "answer", None);
        }
        Ok(s.json())
    }

    /// Interrupts the running turn (and refuses a pending permission).
    pub async fn cancel(&self, key: &str) -> Result<Value> {
        let s = self.live(key).ok_or_else(|| NotFound(format!("no running ACP session for {key}")))?;
        let (sid, pending) = {
            let mut v = lock(&s.view);
            (v.session_id.clone(), v.cancel_permission())
        };
        if let Some(id) = pending {
            s.rpc.reply(id, json!({"outcome": {"outcome": "cancelled"}})).await?;
        }
        s.rpc.notify("session/cancel", json!({"sessionId": sid})).await?;
        Ok(s.json())
    }

    /// Kills the agent. The stored session id stays, so the next prompt resumes it. False when none ran.
    pub fn stop(&self, key: &str) -> bool {
        let Some(s) = lock(&self.sessions).remove(key) else { return false };
        let at = s.at();
        s.mutate(|v| v.end(None, &at));
        s.kill();
        s.persist_turn();
        s.persist_ended();
        true
    }

    /// Stops the sessions of tickets that were closed or canceled elsewhere (the CLI, the TUI, another process),
    /// once their turn is over. The daemon's tick calls it.
    pub fn reap(&self) {
        let idle: Vec<String> = lock(&self.sessions)
            .iter()
            .filter(|(k, s)| !k.starts_with(QUEST_PREFIX) && !matches!(s.state(), State::Working | State::Needs))
            .map(|(k, _)| k.clone())
            .collect();
        let Ok(conn) = self.ctx.db() else { return };
        for key in idle {
            let status: Option<String> = conn
                .query_row("SELECT status FROM tickets WHERE key=?", [&key], |r| r.get(0))
                .optional()
                .ok()
                .flatten();
            if matches!(status.as_deref(), Some("done" | "canceled")) {
                self.stop(&key);
            }
        }
    }

    /// One session's full view, also for one that is not running (`ended`, `resumable`) or does not exist (`none`).
    pub fn view(&self, key: &str) -> Result<Value> {
        let conn = self.ctx.db()?;
        let mut j = match self.get(key) {
            Some(s) => s.json(),
            None => match self.stored_view(&conn, key)? {
                Some(v) => {
                    let mut j = v.json();
                    j["key"] = json!(key);
                    j["resumable"] = json!(v.session_id.is_some());
                    j
                }
                None => return Ok(json!({"key": key, "state": "none"})),
            },
        };
        add_phase_lines(&conn, key, &mut j)?;
        Ok(j)
    }

    /// The fight card's part of a session; `agent: false` is a solo boss, which has no session at all.
    pub fn summary(&self, conn: &Connection, key: &str, agent: bool) -> Value {
        if let Some(s) = self.get(key) {
            return s.summary();
        }
        match self.stored_view(conn, key) {
            Ok(Some(v)) => v.summary(),
            _ if !agent => json!({"state": "solo"}),
            _ => json!({"state": "none"}),
        }
    }

    /// A session's stored turns, newest first, `limit` of them (default 50, at most 200) older than turn id
    /// `before`. Each carries the round it fell in (`null` outside any); `more` says older turns exist.
    pub fn thread(&self, conn: &Connection, key: &str, before: Option<i64>, limit: Option<usize>) -> Result<Value> {
        let limit = limit.unwrap_or(THREAD_DEFAULT).clamp(1, THREAD_MAX);
        let mut turns = crate::db::rows(
            conn,
            "SELECT t.id, t.session, t.kind, t.started, t.ended, t.prompt, t.shown, t.reply, t.tools, t.stop_reason, t.error,
                    (SELECT r.id FROM rounds r WHERE r.started <= t.started AND (r.ended IS NULL OR r.ended >= t.started)
                     ORDER BY r.id DESC LIMIT 1) AS round
             FROM acp_turns t WHERE t.key=?1 AND t.id < ?2 ORDER BY t.id DESC LIMIT ?3",
            params![key, before.unwrap_or(i64::MAX), limit + 1],
        )?;
        let more = turns.len() > limit;
        turns.truncate(limit);
        for t in &mut turns {
            let tools = t["tools"].as_str().and_then(|s| serde_json::from_str(s).ok());
            t["tools"] = tools.unwrap_or_else(|| json!([]));
        }
        Ok(json!({"turns": turns, "more": more}))
    }

    fn stored_view(&self, conn: &Connection, key: &str) -> Result<Option<View>> {
        let row: Option<(Option<String>, String)> = conn
            .query_row("SELECT session_id, cwd FROM acp_sessions WHERE key=?", [key], |r| Ok((r.get(0)?, r.get(1)?)))
            .optional()?;
        Ok(row.map(|(sid, cwd)| {
            let mut v = View::new(&cwd);
            v.session_id = sid;
            v.end(None, &iso_from_ms(self.ctx.now()));
            v
        }))
    }
}

#[cfg(test)]
mod tests;
