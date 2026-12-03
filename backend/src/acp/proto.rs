//! JSON-RPC 2.0 framing (one JSON object per line) and request correlation over any byte stream.
use anyhow::{anyhow, bail, Result};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicI64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncWrite, AsyncWriteExt, BufReader};
use tokio::sync::oneshot;

/// How long the agent has to answer a request (a turn is not bound by it, see `Rpc::request`).
pub const REQUEST_TIMEOUT: Duration = Duration::from_secs(30);

/// A message from the agent that is not a response to one of our requests.
#[derive(Debug, PartialEq)]
pub enum Msg {
    Request { id: Value, method: String, params: Value },
    Notification { method: String, params: Value },
}

type Pending = Mutex<HashMap<i64, oneshot::Sender<Result<Value>>>>;

pub struct Rpc {
    write: tokio::sync::Mutex<Box<dyn AsyncWrite + Send + Unpin>>,
    next_id: AtomicI64,
    pending: Pending,
    closed: AtomicBool,
}

impl Rpc {
    pub fn new(write: impl AsyncWrite + Send + Unpin + 'static) -> Arc<Self> {
        Arc::new(Rpc {
            write: tokio::sync::Mutex::new(Box::new(write)),
            next_id: AtomicI64::new(1),
            pending: Mutex::new(HashMap::new()),
            closed: AtomicBool::new(false),
        })
    }

    async fn send(&self, v: &Value) -> Result<()> {
        let mut line = serde_json::to_vec(v)?;
        line.push(b'\n');
        let mut w = self.write.lock().await;
        w.write_all(&line).await?;
        w.flush().await?;
        Ok(())
    }

    /// Sends a request and waits for its response. `timeout: None` waits as long as the agent takes (a turn).
    pub async fn request(&self, method: &str, params: Value, timeout: Option<Duration>) -> Result<Value> {
        if self.closed.load(Ordering::SeqCst) {
            bail!("agent exited");
        }
        let id = self.next_id.fetch_add(1, Ordering::SeqCst);
        let (tx, rx) = oneshot::channel();
        super::lock(&self.pending).insert(id, tx);
        if let Err(e) = self.send(&json!({"jsonrpc": "2.0", "id": id, "method": method, "params": params})).await {
            super::lock(&self.pending).remove(&id);
            return Err(e.context(format!("sending {method}")));
        }
        let got = match timeout {
            Some(t) => match tokio::time::timeout(t, rx).await {
                Ok(r) => r,
                Err(_) => {
                    super::lock(&self.pending).remove(&id);
                    bail!("the agent did not answer {method} within {}s", t.as_secs());
                }
            },
            None => rx.await,
        };
        got.map_err(|_| anyhow!("agent exited"))?
    }

    pub async fn notify(&self, method: &str, params: Value) -> Result<()> {
        self.send(&json!({"jsonrpc": "2.0", "method": method, "params": params})).await
    }

    /// Answers a request of the agent.
    pub async fn reply(&self, id: Value, result: Value) -> Result<()> {
        self.send(&json!({"jsonrpc": "2.0", "id": id, "result": result})).await
    }

    pub async fn reply_error(&self, id: Value, code: i64, message: &str) -> Result<()> {
        self.send(&json!({"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}})).await
    }

    /// Fails every request still waiting and every later one.
    pub fn fail_all(&self, why: &str) {
        self.closed.store(true, Ordering::SeqCst);
        for (_, tx) in super::lock(&self.pending).drain() {
            let _ = tx.send(Err(anyhow!("{why}")));
        }
    }

    fn complete(&self, m: &Value) {
        let Some(tx) = m["id"].as_i64().and_then(|i| super::lock(&self.pending).remove(&i)) else { return };
        let _ = tx.send(match m.get("error") {
            Some(e) => Err(anyhow!("{}", e["message"].as_str().unwrap_or("agent error"))),
            None => Ok(m["result"].clone()),
        });
    }

    /// Reads lines until the stream ends: responses complete their request, everything else goes to `on`, whose
    /// return value (if any) is written back (the answer to an agent request that needs none from the user).
    pub async fn run_reader(&self, read: impl AsyncRead + Unpin, mut on: impl FnMut(Msg) -> Option<Value>) {
        let mut lines = BufReader::new(read).lines();
        while let Ok(Some(line)) = lines.next_line().await {
            let Ok(m) = serde_json::from_str::<Value>(&line) else { continue };
            let method = m["method"].as_str().map(String::from);
            let msg = match (method, m.get("id")) {
                (Some(method), Some(id)) => Msg::Request { id: id.clone(), method, params: m["params"].clone() },
                (Some(method), None) => Msg::Notification { method, params: m["params"].clone() },
                (None, Some(_)) => {
                    self.complete(&m);
                    continue;
                }
                (None, None) => continue,
            };
            if let Some(reply) = on(msg) {
                let _ = self.send(&reply).await;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{duplex, AsyncReadExt};

    #[tokio::test]
    async fn requests_are_correlated_and_agent_messages_reach_the_handler() {
        let (client, agent) = duplex(4096);
        let (cr, cw) = tokio::io::split(client);
        let (mut ar, mut aw) = tokio::io::split(agent);
        let rpc = Rpc::new(cw);
        let got = Arc::new(Mutex::new(vec![]));
        let g = got.clone();
        let r2 = rpc.clone();
        tokio::spawn(async move {
            r2.run_reader(cr, move |m| {
                let reply = match &m {
                    Msg::Request { id, .. } => {
                        Some(json!({"jsonrpc":"2.0","id":id,"error":{"code":-32601,"message":"no"}}))
                    }
                    _ => None,
                };
                g.lock().unwrap().push(m);
                reply
            })
            .await
        });
        let call = tokio::spawn({
            let rpc = rpc.clone();
            async move { rpc.request("ping", json!({"a": 1}), Some(REQUEST_TIMEOUT)).await }
        });
        let mut buf = [0u8; 256];
        let n = ar.read(&mut buf).await.unwrap();
        let sent: Value = serde_json::from_slice(&buf[..n]).unwrap();
        assert_eq!((sent["method"].as_str(), sent["params"]["a"].as_i64()), (Some("ping"), Some(1)));
        let id = sent["id"].clone();
        let out = format!(
            "{}\n{}\nnot json\n{}\n",
            json!({"jsonrpc":"2.0","method":"session/update","params":{"x":1}}),
            json!({"jsonrpc":"2.0","id":"r-9","method":"session/request_permission","params":{}}),
            json!({"jsonrpc":"2.0","id":id,"result":{"ok":true}}),
        );
        aw.write_all(out.as_bytes()).await.unwrap();
        assert_eq!(call.await.unwrap().unwrap()["ok"], true);
        let n = ar.read(&mut buf).await.unwrap();
        let reply: Value = serde_json::from_slice(&buf[..n]).unwrap();
        assert_eq!((reply["id"].as_str(), reply["error"]["code"].as_i64()), (Some("r-9"), Some(-32601)));
        let got = got.lock().unwrap();
        assert!(matches!(&got[0], Msg::Notification { method, .. } if method == "session/update"));
        assert!(matches!(&got[1], Msg::Request { id, .. } if id == "r-9"));
    }

    #[tokio::test(start_paused = true)]
    async fn a_silent_agent_times_out_after_30_seconds_and_errors_fail_the_request() {
        let (client, _agent) = duplex(4096);
        let (_cr, cw) = tokio::io::split(client);
        let rpc = Rpc::new(cw);
        let e = rpc.request("initialize", json!({}), Some(REQUEST_TIMEOUT)).await.unwrap_err();
        assert!(e.to_string().contains("initialize within 30s"), "{e}");
        assert!(super::super::lock(&rpc.pending).is_empty(), "the timed out request is forgotten");
    }

    #[tokio::test]
    async fn fail_all_fails_waiting_and_later_requests() {
        let (client, _agent) = duplex(4096);
        let (_cr, cw) = tokio::io::split(client);
        let rpc = Rpc::new(cw);
        let waiting = tokio::spawn({
            let rpc = rpc.clone();
            async move { rpc.request("session/prompt", json!({}), None).await }
        });
        tokio::time::sleep(Duration::from_millis(20)).await;
        rpc.fail_all("agent exited");
        assert_eq!(waiting.await.unwrap().unwrap_err().to_string(), "agent exited");
        assert_eq!(rpc.request("x", json!({}), None).await.unwrap_err().to_string(), "agent exited");
    }
}
