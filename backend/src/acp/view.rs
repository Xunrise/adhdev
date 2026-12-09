//! The pure fold of an agent's `session/update` stream into what a frontend shows: state, the streaming message
//! split into typed segments, recent tool calls, the pending permission request, context use and a log.
//! No IO and no clock: callers pass the timestamp.
use crate::util::Conflict;
use anyhow::{bail, Result};
use serde::Serialize;
use serde_json::{json, Value};

/// Window assumed when only the transcript tells how much context is used.
pub const FALLBACK_CONTEXT_SIZE: u64 = 200_000;
const LOG_CAP: usize = 200;
const LOG_SHOWN: usize = 60;
const TOOLS_SHOWN: usize = 8;
const SEGMENTS_IN_SUMMARY: usize = 4;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum State {
    Starting,
    Working,
    /// The agent finished its turn: it is the user's move.
    Turn,
    /// The agent asks for a permission.
    Needs,
    Ended,
}

impl State {
    pub fn as_str(self) -> &'static str {
        match self {
            State::Starting => "starting",
            State::Working => "working",
            State::Turn => "turn",
            State::Needs => "needs",
            State::Ended => "ended",
        }
    }

    /// The agent waits on the user.
    pub fn waiting(self) -> bool {
        matches!(self, State::Turn | State::Needs)
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Segment {
    pub kind: String,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Quest {
    pub title: String,
    pub why: String,
    pub objectives: Vec<String>,
    pub key: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Adventure {
    pub title: String,
    pub goal: String,
    pub key: Option<String>,
    pub quests: Vec<Quest>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(tag = "type", rename_all = "lowercase")]
pub enum Offer {
    Quest(Quest),
    Adventure(Adventure),
}

const TAGS: [&str; 7] = ["say", "status", "ask", "warn", "error", "quest", "adventure"];

/// Splits a reply into segments by its `[[tag]]` line prefixes. Untagged text is `say`; a hook warning quoted as
/// `> **Warning:** ...` is a `warn` of its own.
pub fn segments(msg: &str) -> Vec<Segment> {
    let mut out: Vec<Segment> = vec![];
    let mut kind = "say";
    let mut open = false; // whether an untagged line continues the last segment
    for line in msg.lines().map(str::trim) {
        if let Some(w) = line.strip_prefix("> **Warning:**") {
            out.push(Segment { kind: "warn".into(), text: w.trim().into() });
            open = false;
        } else if let Some((t, rest)) =
            TAGS.iter().find_map(|t| line.strip_prefix(&format!("[[{t}]]")).map(|r| (*t, r.trim())))
        {
            kind = t;
            out.push(Segment { kind: t.into(), text: rest.into() });
            open = true;
        } else if line.is_empty() {
            continue;
        } else {
            match out.last_mut() {
                Some(s) if open => {
                    if !s.text.is_empty() {
                        s.text.push('\n');
                    }
                    s.text.push_str(line);
                }
                _ => {
                    out.push(Segment { kind: kind.into(), text: line.into() });
                    open = true;
                }
            }
        }
    }
    out.retain(|s| !s.text.is_empty());
    out
}

/// `KEY-12: title` -> (Some("KEY-12"), "title"); anything else -> (None, the line).
fn keyed(line: &str) -> (Option<String>, String) {
    let Some((head, rest)) = line.split_once(':') else { return (None, line.into()) };
    let Some((letters, digits)) = head.split_once('-') else { return (None, line.into()) };
    let ok = (2..=5).contains(&letters.len())
        && letters.chars().all(|c| c.is_ascii_uppercase())
        && !digits.is_empty()
        && digits.chars().all(|c| c.is_ascii_digit());
    if ok {
        (Some(head.into()), rest.trim_start().into())
    } else {
        (None, line.into())
    }
}

fn lines_of(text: &str) -> Vec<&str> {
    text.lines().map(str::trim).filter(|l| !l.is_empty()).collect()
}

fn quest(text: &str) -> Option<Quest> {
    let lines = lines_of(text);
    let (key, title) = keyed(lines.first()?);
    let rest = &lines[1..];
    let objectives = rest
        .iter()
        .filter_map(|l| l.strip_prefix("- "))
        .map(|o| o.strip_prefix("[ ] ").or_else(|| o.strip_prefix("[x] ")).unwrap_or(o).trim().to_string())
        .collect();
    let why = rest.iter().find(|l| !l.starts_with('-')).map(|l| l.to_string()).unwrap_or_default();
    Some(Quest { title, why, objectives, key })
}

/// Quests and adventures in reply order. Quests right after an `[[adventure]]` belong to it, until a `say` or
/// `ask` segment closes it.
pub fn offers(segs: &[Segment]) -> Vec<Offer> {
    let mut out = vec![];
    let mut adv: Option<Adventure> = None;
    for s in segs {
        match s.kind.as_str() {
            "adventure" => {
                out.extend(adv.take().map(Offer::Adventure));
                let lines = lines_of(&s.text);
                let (key, title) = keyed(lines.first().copied().unwrap_or("Adventure"));
                adv = Some(Adventure {
                    title,
                    goal: lines.get(1).map(|g| g.to_string()).unwrap_or_default(),
                    key,
                    quests: vec![],
                });
            }
            "quest" => {
                let Some(q) = quest(&s.text) else { continue };
                match adv.as_mut() {
                    Some(a) => a.quests.push(q),
                    None => out.push(Offer::Quest(q)),
                }
            }
            "say" | "ask" => out.extend(adv.take().map(Offer::Adventure)),
            _ => {}
        }
    }
    out.extend(adv.map(Offer::Adventure));
    out
}

/// (checked, total) of the `- [ ]` / `- [x]` lines in a ticket body: a boss's HP is what is left.
pub fn objectives(body: &str) -> (usize, usize) {
    body.lines().map(str::trim).fold((0, 0), |(d, t), l| {
        let l = l.trim_start_matches(['-', '*']).trim_start();
        if l.starts_with("[ ]") {
            (d, t + 1)
        } else if l.starts_with("[x]") || l.starts_with("[X]") {
            (d + 1, t + 1)
        } else {
            (d, t)
        }
    })
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Change {
    pub text: String,
    pub status: String,
    /// The status says "not asked for": work the user did not request.
    pub unasked: bool,
    /// The status says "found": work Claude came across.
    pub found: bool,
}

/// The fenced `changes` block that ends a turn that changed something: what the app's change card shows.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Changes {
    pub headline: String,
    /// What this stretch of work is about so far, a few words for someone glancing at the route map.
    pub so_far: Option<String>,
    pub changes: Vec<Change>,
    pub checked: Vec<String>,
    pub notes: Vec<String>,
}

/// Parses the first ```` ```changes ```` block of a reply; a missing, unterminated or headline-less block is `None`.
/// Lines beyond 4 changes are dropped.
pub fn changes(reply: &str) -> Option<Changes> {
    let mut lines = reply.lines().map(str::trim).skip_while(|l| *l != "```changes").skip(1);
    let mut c = Changes { headline: String::new(), so_far: None, changes: vec![], checked: vec![], notes: vec![] };
    loop {
        let l = lines.next()?; // unterminated: None
        if l.starts_with("```") {
            break;
        }
        if let Some(h) = l.strip_prefix("headline:") {
            c.headline = h.trim().into();
        } else if let Some(x) = l.strip_prefix("so far:") {
            c.so_far = Some(x.trim().to_string()).filter(|x| !x.is_empty());
        } else if let Some(x) = l.strip_prefix("checked:") {
            c.checked.push(x.trim().into());
        } else if let Some(x) = l.strip_prefix("note:") {
            c.notes.push(x.trim().into());
        } else if let Some(x) = l.strip_prefix("- ") {
            let (text, status) = x.split_once('|').unwrap_or((x, ""));
            let status = status.trim().to_string();
            let s = status.to_lowercase();
            if c.changes.len() < 4 && !text.trim().is_empty() {
                c.changes.push(Change {
                    text: text.trim().into(),
                    unasked: s.contains("not asked"),
                    found: s.contains("found"),
                    status,
                });
            }
        }
    }
    c.checked.retain(|x| !x.is_empty());
    c.notes.retain(|x| !x.is_empty());
    (!c.headline.is_empty()).then_some(c)
}

/// Instructions appended to Claude Code's system prompt for a boss: its ticket, and the reply tags the dashboard
/// renders differently.
/// `workflow` is the project's workflow text (empty when the ticket's repo belongs to no project).
pub fn system_prompt(key: &str, title: &str, body: &str, workflow: &str) -> String {
    format!(
        "You are working inside ADHDev dashboard on ticket {key}: {title}.\n\
         Ticket description:\n{body}\n\n\
         The ticket lives in the local adhd tracker; `adhd show {key}` reads it.\n\n\
         The dashboard shows your replies as a game. Start a line with a tag to pick how it shows; a tag applies \
         until the next tag:\n\
         [[status]] one short line about what you are doing now (\"running the tests\"). Use these while you work.\n\
         [[say]] a normal reply to the user. Untagged text counts as this. Keep it short.\n\
         [[ask]] a question you need answered before you can go on.\n\
         [[warn]] something the user should know but does not have to act on.\n\
         [[error]] something failed or blocks you.\n\
         Prefer several short tagged lines over one long paragraph.\n\n\
         End any turn that changed something the user would notice in the app with a fenced block, exactly:\n\
         ```changes\n\
         headline: one line in words the user sees in the app\n\
         so far: under 8 words: what this stretch of work is about so far, for someone glancing at a map of the session\n\
         - a change in app-visible words | status (shipped, not clicked through, not asked for, found by Claude)\n\
         checked: the evidence (tests 41 green, checked live: restarts)\n\
         note: optional suggestion worth pinning\n\
         ```\n\
         At most 4 `- ` lines. Skip the block when nothing visible changed.{workflow}"
    )
}

/// The system prompt of an automatic run (`auto:<ticket>`): one unit at a time, driven by the daemon.
pub fn auto_prompt(ticket: &str, title: &str) -> String {
    format!(
        "You are working inside ADHDev's automatic ladder run for ticket {ticket}: {title}.\n\
         The daemon sends you one unit of the ladder at a time, each with a failing test to make pass. \
         Work in the current directory. Keep replies short."
    )
}

/// The quest giver: a planning agent for the prep screen. It grooms work into round-sized quests.
pub fn quest_giver_prompt(minutes: f64) -> String {
    format!(
        "You are the quest giver in ADHDev dashboard's prep screen. The user works in {minutes:.0}-minute focus \
         rounds and is planning the next one. Your job is grooming: understand the work and break it into units that \
         each fit one round. Ask what they want to get done, look at tickets (`adhd ready`, `adhd show KEY`) and \
         read code when it helps. Do not change code.\n\n\
         A quest is one round of work (about {minutes:.0} minutes) with two to five concrete, checkable subtasks:\n\
         [[quest]] short title (prefix an existing ticket key, like \"TIC-3: ...\", to groom that ticket)\n\
         one line on why it matters\n\
         - [ ] subtask\n\
         - [ ] subtask\n\n\
         Work that needs more than one round is an adventure: a chain of quests done in order. Start it with an \
         [[adventure]] line (title, prefix a ticket key if it grooms one), a line on the goal, then its quests as \
         [[quest]] blocks in the order they should be fought:\n\
         [[adventure]] title\n\
         one line on the goal\n\
         [[quest]] first step ...\n\
         [[quest]] second step ...\n\n\
         Size honestly: if a quest would not fit one round, split it. Use [[say]] for conversation, [[ask]] for \
         questions, [[status]] while you look things up."
    )
}

/// Tokens in the context at the last assistant message of a transcript (JSONL): input + cache creation + cache read.
pub fn transcript_tokens(jsonl: &str) -> Option<u64> {
    jsonl.lines().rev().find_map(|l| {
        let v: Value = serde_json::from_str(l).ok()?;
        let u = v.pointer("/message/usage")?;
        let n = |k: &str| u[k].as_u64().unwrap_or(0);
        Some(n("input_tokens") + n("cache_creation_input_tokens") + n("cache_read_input_tokens"))
    })
}

#[derive(Debug, Clone, Serialize)]
struct Tool {
    id: Value,
    title: Value,
    kind: Value,
    status: Value,
    /// Bytes of the turn's message already streamed when the call started: where it falls in the text.
    offset: usize,
}

/// The turn in progress, kept until `turn_record` takes it.
#[derive(Debug, Clone)]
struct Turn {
    prompt: String,
    seed: bool,
    shown: Option<String>,
    started: String,
    error: Option<String>,
    head_before: Option<String>,
}

/// A finished (or cut short) turn, as stored in `acp_turns`.
#[derive(Debug, Clone)]
pub struct TurnRecord {
    pub kind: &'static str,
    pub started: String,
    pub ended: String,
    pub prompt: String,
    /// What the user sees of the prompt when it differs from what Claude got.
    pub shown: Option<String>,
    /// The raw message: blank lines and indentation intact.
    pub reply: String,
    /// Every tool call of the turn, as a JSON array with each call's `offset` into `reply`.
    pub tools: Value,
    pub stop_reason: Option<String>,
    pub error: Option<String>,
    /// The session's git HEAD when the turn began (see `View::set_head_before`).
    pub head_before: Option<String>,
}

#[derive(Debug, Clone)]
struct Permission {
    request_id: Value,
    title: Value,
    kind: Value,
    options: Value,
    /// The whole `toolCall` of the request (locations, raw input), for the automatic runs' policy.
    call: Value,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Context {
    pub used: u64,
    pub size: u64,
    /// Not reported by the agent: tokens from the transcript over an assumed window.
    pub estimated: bool,
}

#[derive(Debug, Clone)]
pub struct View {
    pub state: State,
    pub session_id: Option<String>,
    pub cwd: String,
    message: String,
    thought: String,
    /// The tool calls of the current turn.
    tools: Vec<Tool>,
    turn: Option<Turn>,
    permission: Option<Permission>,
    log: Vec<Value>,
    /// Segments of the current message already copied to the log (they are logged once complete).
    logged: usize,
    pub context: Option<Context>,
    stop_reason: Option<String>,
    pub error: Option<String>,
    /// `session/load` replays the old conversation as updates; they are not new output.
    pub replaying: bool,
}

impl View {
    pub fn new(cwd: &str) -> Self {
        View {
            state: State::Starting,
            session_id: None,
            cwd: cwd.into(),
            message: String::new(),
            thought: String::new(),
            tools: vec![],
            turn: None,
            permission: None,
            log: vec![],
            logged: 0,
            context: None,
            stop_reason: None,
            error: None,
            replaying: false,
        }
    }

    pub fn note(&mut self, role: &str, text: &str, at: &str) {
        self.log.push(json!({"role": role, "text": text, "at": at}));
        let n = self.log.len();
        if n > LOG_CAP {
            self.log.drain(..n - LOG_CAP);
        }
    }

    /// The handshake is done: it is the user's move.
    pub fn ready(&mut self, session_id: String) {
        self.session_id = Some(session_id);
        self.replaying = false;
        self.state = State::Turn;
    }

    /// The user sends a turn (`seed`: the briefing ADHDev sends on its own). Only a view that waits on the user
    /// takes one.
    pub fn begin_turn(&mut self, text: &str, seed: bool, at: &str) -> Result<()> {
        match self.state {
            State::Turn => {}
            State::Working | State::Needs => bail!(Conflict("a turn is already running".into())),
            State::Starting => bail!(Conflict("the agent is still starting".into())),
            State::Ended => bail!(Conflict("the session ended".into())),
        }
        self.state = State::Working;
        self.message.clear();
        self.thought.clear();
        self.tools.clear();
        self.logged = 0;
        self.stop_reason = None;
        self.turn =
            Some(Turn { prompt: text.into(), seed, shown: None, started: at.into(), error: None, head_before: None });
        self.note("user", text, at);
        Ok(())
    }

    /// Sets what the user sees for the turn in progress.
    pub fn show(&mut self, shown: Option<String>) {
        if let Some(t) = &mut self.turn {
            // The live log's prompt line says the same, so the live thread draws a briefing as one before it is stored.
            if let Some(l) = self.log.iter_mut().rev().find(|l| l["role"] == "user") {
                l["seed"] = json!(t.seed);
                l["shown"] = json!(shown);
            }
            t.shown = shown;
        }
    }

    /// Sets the git HEAD the turn in progress started from.
    pub fn set_head_before(&mut self, head: Option<String>) {
        if let Some(t) = &mut self.turn {
            t.head_before = head;
        }
    }

    /// Takes the turn in progress as a record to store; `None` when there is none (so it is taken once).
    pub fn turn_record(&mut self, ended: &str) -> Option<TurnRecord> {
        let t = self.turn.take()?;
        Some(TurnRecord {
            kind: if t.seed { "seed" } else { "user" },
            started: t.started,
            ended: ended.into(),
            prompt: t.prompt,
            shown: t.shown,
            reply: self.message.clone(),
            tools: json!(self.tools),
            stop_reason: self.stop_reason.clone(),
            error: t.error,
            head_before: t.head_before,
        })
    }

    /// The agent's `session/prompt` answered (`Ok(stop reason)`) or failed.
    pub fn end_turn(&mut self, result: std::result::Result<Option<String>, String>, at: &str) {
        match result {
            Ok(r) => self.stop_reason = r,
            Err(e) => {
                if let Some(t) = &mut self.turn {
                    t.error = Some(e.clone());
                }
                self.error = Some(e);
            }
        }
        self.flush_segments(true, at);
        if let Some(e) = self.error.clone() {
            self.note("error", &e, at);
        }
        let why = self.stop_reason.clone().unwrap_or_default();
        self.note("turn", &why, at);
        self.permission = None;
        if self.state != State::Ended {
            self.state = State::Turn;
        }
    }

    /// The agent is gone (exited, or stopped on purpose with `error: None`).
    pub fn end(&mut self, error: Option<String>, at: &str) {
        if self.state == State::Ended {
            return;
        }
        self.flush_segments(true, at);
        if let Some(e) = error {
            self.note("error", &e, at);
            if let Some(t) = &mut self.turn {
                t.error = Some(e.clone());
            }
            self.error = Some(e);
        }
        self.permission = None;
        self.state = State::Ended;
    }

    /// The agent asks for a permission (`session/request_permission`).
    pub fn ask(&mut self, request_id: Value, params: &Value, at: &str) {
        let title = params["toolCall"]["title"].clone();
        self.note("ask", &format!("permission: {}", title.as_str().unwrap_or("permission")), at);
        self.permission = Some(Permission {
            request_id,
            title,
            kind: params["toolCall"]["kind"].clone(),
            options: params["options"].clone(),
            call: params["toolCall"].clone(),
        });
        self.state = State::Needs;
    }

    /// The user picked an option: returns the id of the agent's request to answer.
    pub fn answer(&mut self, option_id: &str, at: &str) -> Result<Value> {
        let Some(p) = &self.permission else { bail!(Conflict("no pending permission".into())) };
        let Some(opt) = p.options.as_array().and_then(|o| o.iter().find(|o| o["optionId"] == option_id)) else {
            bail!("no such option {option_id}");
        };
        let name = opt["name"].as_str().unwrap_or(option_id).to_string();
        let id = p.request_id.clone();
        self.permission = None;
        self.state = State::Working;
        self.note("answer", &name, at);
        Ok(id)
    }

    /// The pending permission's tool call and the id of its `allow_once` option, when it has one.
    pub fn permission_call(&self) -> Option<(Value, Option<String>)> {
        let p = self.permission.as_ref()?;
        let once = p.options.as_array()?.iter().find(|o| o["kind"] == "allow_once");
        Some((p.call.clone(), once.and_then(|o| o["optionId"].as_str()).map(String::from)))
    }

    /// Drops the pending permission (the user cancels); returns the id of the agent's request to answer.
    pub fn cancel_permission(&mut self) -> Option<Value> {
        self.permission.take().map(|p| p.request_id)
    }

    /// Context use estimated from the transcript; the agent's own `usage_update` wins when it sent one.
    pub fn estimate_context(&mut self, used: u64) {
        if self.context.is_none_or(|c| c.estimated) {
            self.context = Some(Context { used, size: FALLBACK_CONTEXT_SIZE, estimated: true });
        }
    }

    /// Folds one `session/update`; returns how many tool calls it completed.
    pub fn update(&mut self, u: &Value, at: &str) -> u32 {
        if self.replaying {
            return 0;
        }
        let text = u["content"]["text"].as_str().unwrap_or("");
        match u["sessionUpdate"].as_str().unwrap_or("") {
            "agent_message_chunk" => {
                self.message.push_str(text);
                self.flush_segments(false, at);
            }
            "agent_thought_chunk" => self.thought.push_str(text),
            "tool_call" => {
                let title = u["title"].as_str().unwrap_or("tool").to_string();
                self.note("tool", &title, at);
                self.tools.push(Tool {
                    id: u["toolCallId"].clone(),
                    title: u["title"].clone(),
                    kind: u["kind"].clone(),
                    status: u["status"].clone(),
                    offset: self.message.len(),
                });
                return u32::from(u["status"] == "completed");
            }
            "tool_call_update" => {
                let mut completed = false;
                let mut failed = None;
                match self.tools.iter_mut().find(|t| t.id == u["toolCallId"]) {
                    Some(t) => {
                        if !u["status"].is_null() {
                            completed = u["status"] == "completed" && t.status != "completed";
                            if u["status"] == "failed" {
                                failed = t.title.as_str().map(String::from);
                            }
                            t.status = u["status"].clone();
                        }
                        if !u["title"].is_null() {
                            t.title = u["title"].clone();
                        }
                    }
                    None => completed = u["status"] == "completed",
                }
                if let Some(f) = failed {
                    self.note("error", &format!("tool failed: {f}"), at);
                }
                return u32::from(completed);
            }
            "usage_update" => {
                if let Some(used) = u["used"].as_u64() {
                    let size = u["size"].as_u64();
                    self.context =
                        Some(Context { used, size: size.unwrap_or(FALLBACK_CONTEXT_SIZE), estimated: size.is_none() });
                }
            }
            // user_message_chunk (our own prompt echoed), plan, available_commands_update, current_mode_update, ...
            _ => {}
        }
        0
    }

    /// Copies finished segments of the streaming message to the log; the last one is still growing unless the
    /// turn is over.
    fn flush_segments(&mut self, done: bool, at: &str) {
        let segs = segments(&self.message);
        let upto = if done { segs.len() } else { segs.len().saturating_sub(1) };
        for s in segs.iter().take(upto).skip(self.logged) {
            self.note(&s.kind, &s.text, at);
        }
        self.logged = self.logged.max(upto);
    }

    fn status_line(segs: &[Segment]) -> Option<&str> {
        segs.iter().rev().find(|s| s.kind == "status").map(|s| s.text.as_str())
    }

    fn context_json(&self) -> Value {
        self.context.map_or(Value::Null, |c| json!({"used": c.used, "size": c.size, "estimated": c.estimated}))
    }

    fn permission_json(&self) -> Value {
        self.permission
            .as_ref()
            .map_or(Value::Null, |p| json!({"title": p.title, "kind": p.kind, "options": p.options}))
    }

    /// Everything the battle screen shows of one session.
    pub fn json(&self) -> Value {
        let segs = segments(&self.message);
        json!({
            "session": self.session_id, "cwd": self.cwd, "state": self.state.as_str(),
            "message": self.message, "thought": self.thought,
            "segments": segs, "status": Self::status_line(&segs), "offers": offers(&segs),
            "tools": self.tools[self.tools.len().saturating_sub(TOOLS_SHOWN)..], "permission": self.permission_json(), "context": self.context_json(),
            "log": self.log[self.log.len().saturating_sub(LOG_SHOWN)..],
            "stop_reason": self.stop_reason, "error": self.error,
        })
    }

    /// The part of `json()` a fight card needs.
    pub fn summary(&self) -> Value {
        let segs = segments(&self.message);
        json!({
            "state": self.state.as_str(), "status": Self::status_line(&segs),
            "segments": segs[segs.len().saturating_sub(SEGMENTS_IN_SUMMARY)..],
            "permission": self.permission_json(), "context": self.context_json(), "error": self.error,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const AT: &str = "2026-12-02T10:00:00.000Z";

    fn chunk(t: &str) -> Value {
        json!({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": t}})
    }

    fn ready() -> View {
        let mut v = View::new("/repo");
        v.ready("s1".into());
        v
    }

    fn kinds(s: &[Segment]) -> Vec<&str> {
        s.iter().map(|s| s.kind.as_str()).collect()
    }

    #[test]
    fn splits_tags_hook_warnings_and_untagged_text() {
        let s = segments(
            "> **Warning:** hook said nothing\n\n[[status]] reading files\n[[status]] running tests\nAll green.\n[[error]] push failed",
        );
        assert_eq!(kinds(&s), ["warn", "status", "status", "error"]);
        assert_eq!(s[0].text, "hook said nothing");
        assert_eq!(s[2].text, "running tests\nAll green.");
        assert_eq!(segments("just text"), vec![Segment { kind: "say".into(), text: "just text".into() }]);
        // a tag on its own line takes the lines below it; an empty tag drops out
        let s = segments("[[ask]]\nwhich branch?\n[[say]]");
        assert_eq!((kinds(&s), s[0].text.as_str()), (vec!["ask"], "which branch?"));
        // untagged text after a warning is a say again, not part of the warning
        let s = segments("> **Warning:** w\nhello");
        assert_eq!(kinds(&s), ["warn", "say"]);
        assert!(segments("").is_empty());
    }

    #[test]
    fn a_turn_folds_chunks_into_segments_status_and_log() {
        let mut v = ready();
        v.begin_turn("go", false, AT).unwrap();
        assert_eq!(v.state, State::Working);
        v.update(&chunk("[[status]] reading"), AT);
        v.update(&chunk("\n[[say]] he"), AT);
        // the finished segment is logged, the one still growing is not
        assert_eq!(v.log.iter().map(|l| l["role"].as_str().unwrap()).collect::<Vec<_>>(), ["user", "status"]);
        v.update(&chunk("llo"), AT);
        assert_eq!(v.json()["status"], "reading");
        v.end_turn(Ok(Some("end_turn".into())), AT);
        assert_eq!(v.state, State::Turn);
        let j = v.json();
        assert_eq!(j["segments"][1]["text"], "hello");
        assert_eq!(j["log"].as_array().unwrap().last().unwrap()["role"], "turn");
        assert_eq!(j["log"][2]["text"], "hello");
        assert_eq!(j["stop_reason"], "end_turn");
        // the next turn starts from a clean message
        v.begin_turn("again", false, AT).unwrap();
        assert_eq!(v.json()["message"], "");
    }

    #[test]
    fn only_a_waiting_view_takes_a_turn() {
        let mut v = View::new("/r");
        assert!(v.begin_turn("x", false, AT).unwrap_err().downcast_ref::<Conflict>().is_some());
        v.ready("s".into());
        v.begin_turn("x", false, AT).unwrap();
        assert!(v.begin_turn("y", false, AT).unwrap_err().downcast_ref::<Conflict>().is_some());
        v.end(None, AT);
        assert!(v.begin_turn("y", false, AT).unwrap_err().to_string().contains("ended"));
    }

    #[test]
    fn tool_calls_keep_the_last_eight_and_count_completions() {
        let mut v = ready();
        for i in 0..10 {
            let done = v.update(&json!({"sessionUpdate": "tool_call", "toolCallId": format!("t{i}"), "title": format!("tool {i}"), "kind": "read", "status": "pending"}), AT);
            assert_eq!(done, 0);
        }
        let j = v.json();
        assert_eq!((j["tools"].as_array().unwrap().len(), j["tools"][0]["id"].as_str()), (8, Some("t2")));
        let upd = |status: &str| json!({"sessionUpdate": "tool_call_update", "toolCallId": "t9", "status": status, "title": "tool nine"});
        assert_eq!(v.update(&upd("in_progress"), AT), 0);
        assert_eq!(v.update(&upd("completed"), AT), 1);
        assert_eq!(v.update(&upd("completed"), AT), 0, "a repeated update is not a second completion");
        assert_eq!(
            (v.json()["tools"][7]["status"].as_str(), v.json()["tools"][7]["title"].as_str()),
            (Some("completed"), Some("tool nine"))
        );
        // already completed on arrival, and a failure that is logged but not counted
        assert_eq!(
            v.update(
                &json!({"sessionUpdate": "tool_call", "toolCallId": "q", "title": "quick", "status": "completed"}),
                AT
            ),
            1
        );
        let fail = json!({"sessionUpdate": "tool_call_update", "toolCallId": "q", "status": "failed"});
        assert_eq!(v.update(&fail, AT), 0);
        assert!(v.log.iter().any(|l| l["role"] == "error" && l["text"] == "tool failed: quick"));
        // an update for a call that fell out of the list still counts when it completes
        let late = json!({"sessionUpdate": "tool_call_update", "toolCallId": "t0", "status": "completed"});
        assert_eq!(v.update(&late, AT), 1);
    }

    #[test]
    fn a_permission_request_waits_for_an_option_and_answers_by_id() {
        let mut v = ready();
        v.begin_turn("go", false, AT).unwrap();
        let params = json!({"toolCall": {"title": "Run npm test", "kind": "execute"}, "options": [
            {"optionId": "allow", "name": "Allow once", "kind": "allow_once"}, {"optionId": "deny", "name": "Reject", "kind": "reject_once"}]});
        v.ask(json!(7), &params, AT);
        assert_eq!(v.state, State::Needs);
        let j = v.json();
        assert_eq!(
            (j["permission"]["title"].as_str(), j["permission"]["options"][1]["optionId"].as_str()),
            (Some("Run npm test"), Some("deny"))
        );
        assert!(j["permission"].get("request_id").is_none());
        assert!(v.answer("nope", AT).unwrap_err().to_string().contains("no such option"));
        assert_eq!(v.answer("allow", AT).unwrap(), json!(7));
        assert_eq!(v.state, State::Working);
        assert!(v.json()["permission"].is_null());
        assert!(v.log.iter().any(|l| l["role"] == "answer" && l["text"] == "Allow once"));
        assert!(v.answer("allow", AT).unwrap_err().downcast_ref::<Conflict>().is_some());
        v.ask(json!("x"), &params, AT);
        assert_eq!(v.cancel_permission(), Some(json!("x")));
    }

    #[test]
    fn context_comes_from_usage_updates_else_the_transcript_marked_estimated() {
        let mut v = ready();
        assert!(v.json()["context"].is_null());
        v.estimate_context(40_000);
        assert_eq!(v.json()["context"], json!({"used": 40_000, "size": 200_000, "estimated": true}));
        v.update(&json!({"sessionUpdate": "usage_update", "used": 146_000, "size": 1_000_000}), AT);
        assert_eq!(v.json()["context"], json!({"used": 146_000, "size": 1_000_000, "estimated": false}));
        v.estimate_context(5);
        assert_eq!(v.context.unwrap().used, 146_000, "the agent's number is not overwritten");
        let jsonl = "{\"type\":\"user\"}\n{\"message\":{\"usage\":{\"input_tokens\":3,\"cache_creation_input_tokens\":100,\"cache_read_input_tokens\":900,\"output_tokens\":50}}}\n{\"type\":\"system\"}\n";
        assert_eq!(transcript_tokens(jsonl), Some(1003));
        assert_eq!(transcript_tokens("{}\n"), None);
    }

    #[test]
    fn every_other_update_kind_is_ignored_and_replayed_history_too() {
        let mut v = ready();
        v.begin_turn("go", false, AT).unwrap();
        v.update(&json!({"sessionUpdate": "agent_thought_chunk", "content": {"type": "text", "text": "hmm"}}), AT);
        assert_eq!(v.json()["thought"], "hmm");
        for kind in ["user_message_chunk", "plan", "available_commands_update", "current_mode_update", "something_new"]
        {
            assert_eq!(v.update(&json!({"sessionUpdate": kind, "content": {"type": "text", "text": "x"}}), AT), 0);
        }
        assert_eq!(v.json()["message"], "");
        v.replaying = true;
        v.update(&chunk("old words"), AT);
        assert_eq!(v.json()["message"], "");
        // a non-text content block adds nothing
        v.replaying = false;
        v.update(&json!({"sessionUpdate": "agent_message_chunk", "content": {"type": "image"}}), AT);
        assert_eq!(v.json()["message"], "");
    }

    #[test]
    fn the_agent_exiting_ends_the_view_with_an_error_and_the_log_is_capped() {
        let mut v = ready();
        v.begin_turn("go", false, AT).unwrap();
        v.update(&chunk("[[say]] half"), AT);
        v.end(Some("agent exited".into()), AT);
        assert_eq!((v.state, v.json()["error"].as_str()), (State::Ended, Some("agent exited")));
        assert!(v.log.iter().any(|l| l["text"] == "half"), "what was said is kept in the log");
        v.end_turn(Err("agent exited".into()), AT);
        assert_eq!(v.state, State::Ended, "a late turn result does not revive it");
        for i in 0..300 {
            v.note("x", &i.to_string(), AT);
        }
        assert_eq!((v.log.len(), v.json()["log"].as_array().unwrap().len()), (200, 60));
        assert_eq!(v.log.last().unwrap()["text"], "299");
    }

    #[test]
    fn the_summary_carries_what_a_fight_card_shows() {
        let mut v = ready();
        v.begin_turn("go", false, AT).unwrap();
        v.update(&chunk("[[status]] a\n[[say]] b\n[[say]] c\n[[warn]] d\n[[say]] e\n[[status]] last"), AT);
        let s = v.summary();
        assert_eq!(
            (s["state"].as_str(), s["status"].as_str(), s["segments"].as_array().unwrap().len()),
            (Some("working"), Some("last"), 4)
        );
        assert_eq!(s["segments"][3]["text"], "last");
        assert!(s["permission"].is_null() && s["context"].is_null() && s.get("log").is_none());
    }

    #[test]
    fn a_turn_record_carries_the_head_the_turn_started_from() {
        let mut v = ready();
        v.begin_turn("go", false, AT).unwrap();
        v.set_head_before(Some("abc".into()));
        assert_eq!(v.turn_record(AT).unwrap().head_before.as_deref(), Some("abc"));
    }

    #[test]
    fn the_changes_block_parses_with_flags_and_caps_at_four() {
        let r = "Done.\n```changes\nheadline: Tasks restart\n- A moved task restarts | shipped\n\
                 - Blocker rows | Not asked for\n- Pill | found by Claude\n- no status\n- fifth\n- sixth | x\n\
                 checked: tests 41 green\nchecked: checked live: restarts\nnote: pin the restart\n```\nmore";
        let c = changes(r).unwrap();
        assert_eq!(c.headline, "Tasks restart");
        assert_eq!(c.changes.len(), 4, "extra lines dropped");
        let flags: Vec<_> = c.changes.iter().map(|x| (x.unasked, x.found)).collect();
        assert_eq!(flags, [(false, false), (true, false), (false, true), (false, false)]);
        assert_eq!((c.changes[0].text.as_str(), c.changes[0].status.as_str()), ("A moved task restarts", "shipped"));
        assert_eq!(c.changes[3].status, "");
        assert_eq!(c.checked, ["tests 41 green", "checked live: restarts"]);
        assert_eq!(c.notes, ["pin the restart"]);
        assert_eq!(c.so_far, None, "the line is optional");
        let c = changes("```changes\nheadline: H\nso far: Restarts and retries\n```").unwrap();
        assert_eq!(c.so_far.as_deref(), Some("Restarts and retries"));
        assert_eq!(changes("```changes\nheadline: H\nso far:\n```").unwrap().so_far, None);
    }

    #[test]
    fn a_missing_or_malformed_changes_block_is_none() {
        for r in [
            "",
            "just words",
            "```changes\nheadline: never closed\n- a | b",
            "```changes\n- no headline | x\n```",
            "```changes\nheadline:\n```",
            "```rust\nheadline: wrong fence\n```",
            "```changes\n%%%junk\n```",
        ] {
            assert_eq!(changes(r), None, "{r:?}");
        }
        assert!(changes("```changes\nheadline: h\n```").unwrap().changes.is_empty());
    }

    #[test]
    fn the_system_prompt_asks_for_the_changes_block() {
        assert!(system_prompt("D-1", "t", "b", "").contains("```changes"));
    }

    #[test]
    fn quests_parse_keyed_and_unkeyed_with_objectives_and_why() {
        let segs = segments(
            "[[quest]] WIS-3: tidy the parser\nit unblocks the release\n- [ ] split the lexer\n- second step\n\
             [[quest]] write the docs\n- [ ] outline",
        );
        let o = offers(&segs);
        assert_eq!(o.len(), 2);
        let Offer::Quest(q) = &o[0] else { panic!("{o:?}") };
        assert_eq!(
            (q.key.as_deref(), q.title.as_str(), q.why.as_str()),
            (Some("WIS-3"), "tidy the parser", "it unblocks the release")
        );
        assert_eq!(q.objectives, ["split the lexer", "second step"]);
        let Offer::Quest(q) = &o[1] else { panic!() };
        assert_eq!(
            (q.key.clone(), q.title.as_str(), q.why.as_str(), q.objectives.len()),
            (None, "write the docs", "", 1)
        );
        assert_eq!(serde_json::to_value(&o[0]).unwrap()["type"], "quest");
    }

    #[test]
    fn an_adventure_collects_the_quests_after_it_until_a_say_or_ask_closes_it() {
        let segs = segments(
            "[[adventure]] DEM-1: ship it\nget the release out\n[[quest]] first\n- [ ] a\n[[quest]] second\n- [ ] b\n\
             [[say]] that is the plan\n[[quest]] loose one\n- [ ] c\n[[adventure]] second adventure\nanother goal\n[[quest]] only",
        );
        let o = offers(&segs);
        assert_eq!(o.len(), 3);
        let Offer::Adventure(a) = &o[0] else { panic!("{o:?}") };
        assert_eq!(
            (a.key.as_deref(), a.title.as_str(), a.goal.as_str(), a.quests.len()),
            (Some("DEM-1"), "ship it", "get the release out", 2)
        );
        assert!(matches!(&o[1], Offer::Quest(q) if q.title == "loose one"));
        let Offer::Adventure(a) = &o[2] else { panic!() };
        assert_eq!((a.key.clone(), a.quests.len()), (None, 1), "an adventure still open at the end is offered");
        assert_eq!(serde_json::to_value(&o[0]).unwrap()["quests"][1]["title"], "second");
        assert!(offers(&segments("[[say]] nothing to offer")).is_empty());
    }

    #[test]
    fn keys_need_two_to_five_capitals_a_dash_digits_and_a_colon() {
        assert_eq!(keyed("AB-1: x").0.as_deref(), Some("AB-1"));
        assert_eq!(keyed("ABCDE-12:y"), (Some("ABCDE-12".into()), "y".into()));
        for no in ["A-1: x", "ABCDEF-1: x", "ab-1: x", "AB-x: x", "AB-1 x", "see AB-1: x", "AB-: x"] {
            assert_eq!(keyed(no).0, None, "{no}");
        }
    }

    #[test]
    fn objectives_count_checked_and_open_boxes() {
        assert_eq!(objectives("intro\n- [ ] a\n- [x] b\n* [X] c\n  - [ ] d\nnot - [ ] a box"), (2, 4));
        assert_eq!(objectives("nothing"), (0, 0));
    }

    #[test]
    fn prompts_carry_the_ticket_and_the_tags() {
        let p = system_prompt("DEM-1", "the title", "the body", "");
        assert!(
            p.contains("DEM-1: the title")
                && p.contains("the body")
                && p.contains("[[status]]")
                && p.contains("[[error]]")
        );
        let q = quest_giver_prompt(25.0);
        assert!(q.contains("25-minute") && q.contains("[[quest]]") && q.contains("[[adventure]]"));
    }
    fn tool(id: &str) -> Value {
        json!({"sessionUpdate": "tool_call", "toolCallId": id, "title": id, "kind": "read", "status": "pending"})
    }

    #[test]
    fn a_turn_record_keeps_blank_lines_and_indentation() {
        let mut v = ready();
        v.begin_turn("go", false, AT).unwrap();
        let msg = "[[say]] Here:\n\n```rust\nfn main() {\n    run();\n}\n```\n\nDone.";
        v.update(&chunk(msg), AT);
        v.end_turn(Ok(Some("end_turn".into())), "later");
        let r = v.turn_record("later").unwrap();
        assert_eq!((r.reply.as_str(), r.prompt.as_str(), r.kind), (msg, "go", "user"));
        assert_eq!((r.started.as_str(), r.ended.as_str()), (AT, "later"));
        assert_eq!((r.stop_reason.as_deref(), r.error), (Some("end_turn"), None));
        assert!(v.turn_record("later").is_none(), "a turn is taken once");
    }

    #[test]
    fn tool_offsets_split_the_text_and_the_record_keeps_every_call() {
        let mut v = ready();
        v.begin_turn("go", false, AT).unwrap();
        v.update(&chunk("before "), AT);
        v.update(&tool("a"), AT);
        v.update(&chunk("middle "), AT);
        for i in 0..9 {
            v.update(&tool(&format!("b{i}")), AT);
        }
        v.update(&chunk("after"), AT);
        v.end_turn(Ok(None), AT);
        let r = v.turn_record(AT).unwrap();
        let tools = r.tools.as_array().unwrap();
        assert_eq!(tools.len(), 10, "the 8-item cap is for the live json only");
        let at = |i: usize| tools[i]["offset"].as_u64().unwrap() as usize;
        assert_eq!((&r.reply[..at(0)], &r.reply[at(0)..at(1)], &r.reply[at(9)..]), ("before ", "middle ", "after"));
        // a new turn starts without the old calls
        v.begin_turn("next", false, AT).unwrap();
        assert!(v.json()["tools"].as_array().unwrap().is_empty());
    }

    #[test]
    fn the_seed_kind_and_a_cut_short_turn_are_recorded() {
        let mut v = ready();
        v.begin_turn("briefing", true, AT).unwrap();
        v.update(&chunk("half a rep"), AT);
        v.end(Some("agent exited".into()), AT);
        let r = v.turn_record(AT).unwrap();
        assert_eq!((r.kind, r.reply.as_str(), r.error.as_deref()), ("seed", "half a rep", Some("agent exited")));
        assert!(ready().turn_record(AT).is_none(), "no turn, no record");
        let mut v = ready();
        v.begin_turn("briefing", true, AT).unwrap();
        v.show(Some("what the user typed".into()));
        assert_eq!(v.turn_record(AT).unwrap().shown.as_deref(), Some("what the user typed"));
        let mut v = ready();
        v.begin_turn("briefing", true, AT).unwrap();
        v.show(Some("typed".into()));
        let line = v.log.iter().rev().find(|l| l["role"] == "user").unwrap();
        assert_eq!(
            (&line["seed"], &line["shown"]),
            (&json!(true), &json!("typed")),
            "the live line says it is a briefing"
        );
    }
}
