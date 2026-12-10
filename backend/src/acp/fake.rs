//! A scripted agent for tests: speaks ACP over an in-process pipe, so the daemon's whole path (framing, fold,
//! routes, signals) runs without `claude-agent-acp`. One `Fake` hands out an agent per spawn and records
//! everything the daemon sent it.
use super::{Spawn, Transport};
use serde_json::{json, Value};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use tokio::io::{duplex, AsyncBufReadExt, AsyncWrite, AsyncWriteExt, BufReader};
use tokio::sync::mpsc;

#[derive(Clone, Default)]
pub struct Cfg {
    /// `agentCapabilities.loadSession` in the initialize answer.
    pub load_session: bool,
    /// `session/load` fails.
    pub fail_load: bool,
    /// Never answers `initialize`.
    pub silent_init: bool,
    /// `session/update` payloads streamed when a prompt arrives.
    pub updates: Vec<Value>,
    /// Asks permission (options `allow` and `reject`) after the updates and ends the turn once answered.
    pub permission: bool,
    /// The `toolCall` of the permission request (default: an `execute` titled "Run the tests").
    pub tool_call: Option<Value>,
    /// Keeps the turn open until `release()` or a `session/cancel`.
    pub hold: bool,
    /// Drops the connection when a prompt arrives.
    pub crash_on_prompt: bool,
    /// Text replayed as an `agent_message_chunk` while loading a session.
    pub replay_on_load: Option<String>,
}

enum Ctl {
    Send(Value),
    Release,
    Crash,
}

#[derive(Default)]
struct Inner {
    cfg: Mutex<Cfg>,
    received: Mutex<Vec<Value>>,
    agents: Mutex<Vec<mpsc::UnboundedSender<Ctl>>>,
    spawned: AtomicUsize,
    sessions: AtomicUsize,
}

#[derive(Clone, Default)]
pub struct Fake(Arc<Inner>);

pub fn chunk(text: &str) -> Value {
    json!({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": text}})
}

impl Fake {
    pub fn configure(&self, f: impl FnOnce(&mut Cfg)) {
        f(&mut self.0.cfg.lock().unwrap());
    }

    pub fn spawn(&self) -> Spawn {
        let inner = self.0.clone();
        Arc::new(move |_cwd, _key| {
            inner.spawned.fetch_add(1, Ordering::SeqCst);
            let (client, agent) = duplex(1 << 16);
            let (cr, cw) = tokio::io::split(client);
            let (ar, aw) = tokio::io::split(agent);
            let (tx, rx) = mpsc::unbounded_channel();
            inner.agents.lock().unwrap().push(tx);
            tokio::spawn(run(inner.clone(), BufReader::new(ar), aw, rx));
            Ok(Transport { read: Box::new(cr), write: Box::new(cw), child: None })
        })
    }

    /// Everything the daemon sent, requests and notifications, in order.
    pub fn received(&self) -> Vec<Value> {
        self.0.received.lock().unwrap().clone()
    }

    /// The params of every message with this method.
    pub fn params(&self, method: &str) -> Vec<Value> {
        self.received().into_iter().filter(|m| m["method"] == method).map(|m| m["params"].clone()).collect()
    }

    pub fn spawns(&self) -> usize {
        self.0.spawned.load(Ordering::SeqCst)
    }

    fn ctl(&self, c: Ctl) {
        if let Some(a) = self.0.agents.lock().unwrap().last() {
            let _ = a.send(c);
        }
    }

    /// A message from the newest agent to the daemon.
    pub fn send(&self, v: Value) {
        self.ctl(Ctl::Send(v));
    }

    pub fn update(&self, u: Value) {
        self.send(json!({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "x", "update": u}}));
    }

    /// Ends a held turn.
    pub fn release(&self) {
        self.ctl(Ctl::Release);
    }

    /// The agent process dies.
    pub fn crash(&self) {
        self.ctl(Ctl::Crash);
    }
}

async fn put(w: &mut (impl AsyncWrite + Unpin), v: Value) {
    let mut line = v.to_string();
    line.push('\n');
    let _ = w.write_all(line.as_bytes()).await;
    let _ = w.flush().await;
}

async fn run(
    inner: Arc<Inner>,
    mut read: BufReader<impl tokio::io::AsyncRead + Unpin>,
    mut w: impl AsyncWrite + Unpin,
    mut rx: mpsc::UnboundedReceiver<Ctl>,
) {
    let mut held: Option<Value> = None; // the open prompt's id
    let mut asking = false; // a permission request is out; its answer ends the turn
    let mut line = String::new();
    loop {
        let m: Value = tokio::select! {
            n = read.read_line(&mut line) => {
                if n.unwrap_or(0) == 0 { return }
                let v = serde_json::from_str(line.trim()).unwrap_or(Value::Null);
                line.clear();
                v
            }
            c = rx.recv() => match c {
                Some(Ctl::Send(v)) => { put(&mut w, v).await; continue }
                Some(Ctl::Release) => {
                    if let Some(id) = held.take() { put(&mut w, json!({"jsonrpc":"2.0","id":id,"result":{"stopReason":"end_turn"}})).await }
                    continue
                }
                Some(Ctl::Crash) | None => return,
            },
        };
        inner.received.lock().unwrap().push(m.clone());
        let cfg = inner.cfg.lock().unwrap().clone();
        let id = m["id"].clone();
        match m["method"].as_str() {
            Some("initialize") if !cfg.silent_init => {
                put(&mut w, json!({"jsonrpc":"2.0","id":id,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":cfg.load_session}}})).await
            }
            Some("session/new") => {
                let n = inner.sessions.fetch_add(1, Ordering::SeqCst) + 1;
                put(&mut w, json!({"jsonrpc":"2.0","id":id,"result":{"sessionId":format!("fake-{n}")}})).await
            }
            Some("session/load") => {
                if cfg.fail_load {
                    put(&mut w, json!({"jsonrpc":"2.0","id":id,"error":{"code":-32000,"message":"no such session"}})).await
                } else {
                    if let Some(t) = &cfg.replay_on_load {
                        let u = json!({"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":t}});
                        put(&mut w, json!({"jsonrpc":"2.0","method":"session/update","params":{"update":u}})).await;
                    }
                    put(&mut w, json!({"jsonrpc":"2.0","id":id,"result":{}})).await
                }
            }
            Some("session/prompt") => {
                if cfg.crash_on_prompt {
                    return;
                }
                for u in &cfg.updates {
                    put(&mut w, json!({"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"x","update":u}})).await;
                }
                if cfg.permission {
                    asking = true;
                    held = Some(id);
                    let call = cfg.tool_call.clone().unwrap_or(json!({"title":"Run the tests","kind":"execute"}));
                    let params = json!({"sessionId":"x","toolCall":call,"options":[
                        {"optionId":"allow","name":"Allow once","kind":"allow_once"},{"optionId":"reject","name":"Reject","kind":"reject_once"}]});
                    put(&mut w, json!({"jsonrpc":"2.0","id":"perm-1","method":"session/request_permission","params":params})).await;
                } else if cfg.hold {
                    held = Some(id);
                } else {
                    put(&mut w, json!({"jsonrpc":"2.0","id":id,"result":{"stopReason":"end_turn"}})).await
                }
            }
            Some("session/cancel") => {
                if let Some(id) = held.take() {
                    put(&mut w, json!({"jsonrpc":"2.0","id":id,"result":{"stopReason":"cancelled"}})).await
                }
            }
            None if asking && m["id"] == "perm-1" => {
                asking = false;
                let why = if m["result"]["outcome"]["outcome"] == "cancelled" { "cancelled" } else { "end_turn" };
                if let Some(id) = held.take() {
                    put(&mut w, json!({"jsonrpc":"2.0","id":id,"result":{"stopReason":why}})).await
                }
            }
            _ => {}
        }
    }
}
