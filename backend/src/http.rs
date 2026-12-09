//! The HTTP API on 127.0.0.1. It can type into Claude sessions, so only same-origin requests from this
//! machine are served: the Host must be localhost/127.0.0.1 and every non-GET needs `x-tk: 1`.
use crate::ctx::Ctx;
use crate::prompt::{self, Timing, TmuxPane};
use crate::tmux::PaneRef;
use crate::util::{iso_from_ms, ms_from_iso, now_ms};
use crate::{sessions, summary, tickets, tools};
use axum::body::Bytes;
use axum::extract::{Path, Request, State};
use axum::http::StatusCode;
use axum::middleware::{self, Next};
use axum::response::sse::{Event, KeepAlive, Sse};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use futures_util::stream::{self, Stream, StreamExt};
use serde_json::{json, Value};
use std::convert::Infallible;
use std::sync::{Arc, Mutex};
use tokio::sync::broadcast;
use tokio_stream::wrappers::BroadcastStream;

pub struct AppState {
    pub ctx: Ctx,
    /// Claude sessions over ACP, also reachable from tools through `ctx.hub()`.
    pub acp: Arc<crate::acp::Hub>,
    tx: broadcast::Sender<String>,
    last: Mutex<String>,
    started_ms: i64,
    pub port: std::sync::atomic::AtomicU16,
}

impl AppState {
    pub fn new(ctx: Ctx) -> Arc<Self> {
        let spawn = crate::acp::real_spawn(ctx.clone());
        Self::with_spawn(ctx, spawn)
    }

    /// With another way to start agents (tests hand out in-process fakes).
    pub fn with_spawn(ctx: Ctx, spawn: crate::acp::Spawn) -> Arc<Self> {
        Arc::new(AppState {
            acp: crate::acp::Hub::new(ctx.clone(), spawn),
            ctx,
            tx: broadcast::channel(16).0,
            last: Mutex::new(String::new()),
            started_ms: now_ms(),
            port: 0.into(),
        })
    }

    /// Publishes the summary to SSE listeners when it changed since the last tick. Hooks write the database
    /// from other processes, so the stream polls a digest instead of being pushed to.
    /// Completes a focus block whose time is up, so a round ends even when no app is open, and stops the Claude
    /// sessions of tickets closed elsewhere.
    pub fn expire(&self) {
        if let Err(e) = self.ctx.db().and_then(|c| crate::focus::tick(&c, self.ctx.now())) {
            eprintln!("focus tick: {e:#}");
        }
        self.acp.reap();
    }

    pub fn tick(&self) {
        if self.tx.receiver_count() == 0 {
            return;
        }
        let Ok(s) = summary::summary(&self.ctx) else { return };
        let s = s.to_string();
        let mut last = self.last.lock().unwrap_or_else(|e| e.into_inner());
        if *last != s {
            *last = s.clone();
            let _ = self.tx.send(s);
        }
    }
}

struct ApiError(StatusCode, String);

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        (self.0, Json(json!({"error": self.1}))).into_response()
    }
}

impl From<anyhow::Error> for ApiError {
    fn from(e: anyhow::Error) -> Self {
        let status = if e.downcast_ref::<crate::util::NotFound>().is_some() {
            StatusCode::NOT_FOUND
        } else if e.downcast_ref::<crate::util::Conflict>().is_some() {
            StatusCode::CONFLICT
        } else {
            StatusCode::BAD_REQUEST
        };
        ApiError(status, format!("{e:#}"))
    }
}

type ApiResult = Result<Json<Value>, ApiError>;

async fn blocking<T: Send + 'static>(f: impl FnOnce() -> anyhow::Result<T> + Send + 'static) -> Result<T, ApiError> {
    tokio::task::spawn_blocking(f)
        .await
        .map_err(|e| ApiError(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?
        .map_err(ApiError::from)
}

fn host_ok(host: &str) -> bool {
    let Some((name, port)) = host.rsplit_once(':') else { return false };
    (name == "localhost" || name == "127.0.0.1") && !port.is_empty() && port.chars().all(|c| c.is_ascii_digit())
}

async fn guard(req: Request, next: Next) -> Response {
    let host = req.headers().get("host").and_then(|h| h.to_str().ok()).unwrap_or("");
    if !host_ok(host) {
        return ApiError(StatusCode::FORBIDDEN, "bad host".into()).into_response();
    }
    if req.method() != axum::http::Method::GET && req.headers().get("x-tk").and_then(|h| h.to_str().ok()) != Some("1") {
        return ApiError(StatusCode::FORBIDDEN, "missing x-tk header".into()).into_response();
    }
    next.run(req).await
}

pub fn router(state: Arc<AppState>) -> Router {
    Router::new()
        .route("/api/health", get(health))
        .route("/api/summary", get(summary_route))
        .route("/api/stream", get(stream_route))
        .route("/api/tools", get(|| async { Json(tools::describe()) }))
        .route("/api/tools/:name", post(tool_route))
        .route("/api/state", get(state_route))
        .route("/api/board", get(board_route))
        .route("/api/focus/history", get(focus_history_route))
        .route("/api/rounds", get(rounds_route))
        .route("/api/ingest", post(ingest_route))
        .route("/api/outbox", get(outbox_route))
        .route("/api/outbox/ack", post(outbox_ack_route))
        .route("/api/fights", get(fights_route))
        .route("/api/acp/:key", get(acp_get))
        .route("/api/acp/:key/thread", get(acp_thread))
        .route("/api/acp/:key/route", get(acp_route))
        .route("/api/acp/:key/notes", get(acp_notes))
        .route("/api/acp/:key/start", post(acp_start))
        .route("/api/acp/:key/prompt", post(acp_prompt))
        .route("/api/acp/:key/permission", post(acp_permission))
        .route("/api/acp/:key/cancel", post(acp_cancel))
        .route("/api/acp/:key/stop", post(acp_stop))
        .route("/api/acp/:key/relaunch", post(acp_relaunch))
        .route("/api/pane/:sid", get(pane_screen))
        .route("/api/pane/:sid/send", post(pane_send))
        .layer(middleware::from_fn(guard))
        .with_state(state)
}

async fn health(State(s): State<Arc<AppState>>) -> Json<Value> {
    Json(json!({
        "pid": std::process::id(), "port": s.port.load(std::sync::atomic::Ordering::Relaxed), "db": s.ctx.db_path,
        "started": iso_from_ms(s.started_ms), "uptime_s": (now_ms() - s.started_ms) / 1000, "version": env!("CARGO_PKG_VERSION"),
        "build": crate::util::build_id(),
        "acp": s.ctx.db().map(|c| crate::acp::agent_status(&c)).unwrap_or_else(|_| json!({"bin": null, "usable": false})),
    }))
}

async fn summary_route(State(s): State<Arc<AppState>>) -> ApiResult {
    Ok(Json(blocking(move || summary::summary(&s.ctx)).await?))
}

async fn stream_route(State(s): State<Arc<AppState>>) -> Sse<impl Stream<Item = Result<Event, Infallible>>> {
    let rx = s.tx.subscribe();
    let first = tokio::task::spawn_blocking(move || {
        summary::summary(&s.ctx).map(|v| v.to_string()).unwrap_or_else(|_| "{}".into())
    })
    .await
    .unwrap_or_default();
    let ev = |d: String| Ok(Event::default().event("summary").data(d));
    let head = stream::once(async move { ev(first) });
    let tail = BroadcastStream::new(rx)
        .filter_map(|m| async move { m.ok().map(|d| Ok(Event::default().event("summary").data(d))) });
    Sse::new(head.chain(tail)).keep_alive(KeepAlive::default())
}

async fn tool_route(State(s): State<Arc<AppState>>, Path(name): Path<String>, body: Bytes) -> ApiResult {
    if !tools::TOOLS.iter().any(|t| t.name == name) {
        return Err(ApiError(StatusCode::NOT_FOUND, format!("no tool {name}")));
    }
    let args: Value = if body.is_empty() {
        json!({})
    } else {
        serde_json::from_slice(&body).map_err(|e| ApiError(StatusCode::BAD_REQUEST, format!("bad JSON: {e}")))?
    };
    Ok(Json(blocking(move || tools::call(&s.ctx, &name, args)).await?))
}

async fn board_route(State(s): State<Arc<AppState>>) -> ApiResult {
    Ok(Json(blocking(move || crate::board::get(&s.ctx)).await?))
}

#[derive(serde::Deserialize)]
struct Limit {
    limit: Option<i64>,
}

/// Ended focus blocks, newest first. `?limit=` (default 100).
async fn focus_history_route(
    State(s): State<Arc<AppState>>,
    axum::extract::Query(q): axum::extract::Query<Limit>,
) -> ApiResult {
    Ok(Json(blocking(move || crate::focus::history(&s.ctx.db()?, q.limit.unwrap_or(100)).map(Value::Array)).await?))
}

/// Finished rounds with their breakdown, newest first. `?limit=` (default 100).
async fn rounds_route(
    State(s): State<Arc<AppState>>,
    axum::extract::Query(q): axum::extract::Query<Limit>,
) -> ApiResult {
    Ok(Json(blocking(move || crate::focus::rounds(&s.ctx.db()?, q.limit.unwrap_or(100)).map(Value::Array)).await?))
}

/// `{"source": "...", "items": [...]}`: upserts external items (see `items::ingest`).
async fn ingest_route(State(s): State<Arc<AppState>>, Json(body): Json<Value>) -> ApiResult {
    blocking(move || {
        let source = body["source"].as_str().ok_or_else(|| anyhow::anyhow!("source required"))?;
        let items = body["items"].as_array().ok_or_else(|| anyhow::anyhow!("items required"))?;
        let n = crate::items::ingest(&s.ctx.db()?, s.ctx.now(), source, items)?;
        Ok(json!({"ingested": n}))
    })
    .await
    .map(Json)
}

#[derive(serde::Deserialize)]
struct OutboxQuery {
    source: Option<String>,
}

/// Pending write-backs, oldest first. `?source=` filters (see `items::pending`).
async fn outbox_route(
    State(s): State<Arc<AppState>>,
    axum::extract::Query(q): axum::extract::Query<OutboxQuery>,
) -> ApiResult {
    Ok(Json(blocking(move || crate::items::pending(&s.ctx.db()?, q.source.as_deref()).map(Value::Array)).await?))
}

/// `{"ids": [n, ...]}`: marks rows acked; unknown and already acked ids are ignored. Returns `{"acked": n}`.
async fn outbox_ack_route(State(s): State<Arc<AppState>>, Json(body): Json<Value>) -> ApiResult {
    blocking(move || {
        let ids = body["ids"]
            .as_array()
            .and_then(|a| a.iter().map(Value::as_i64).collect::<Option<Vec<_>>>())
            .ok_or_else(|| anyhow::anyhow!("ids must be an array of integers"))?;
        Ok(json!({"acked": crate::items::ack(&s.ctx.db()?, s.ctx.now(), &ids)?}))
    })
    .await
    .map(Json)
}

/// Fights with their bosses and the session card of each (see `acp::fights::list`).
async fn fights_route(State(s): State<Arc<AppState>>) -> ApiResult {
    Ok(Json(blocking(move || crate::acp::fights::list(&s.ctx, &s.acp)).await?))
}

fn body_json(body: &Bytes) -> Result<Value, ApiError> {
    if body.is_empty() {
        return Ok(json!({}));
    }
    serde_json::from_slice(body).map_err(|e| ApiError(StatusCode::BAD_REQUEST, format!("bad JSON: {e}")))
}

fn required(v: &Value, field: &str) -> Result<String, ApiError> {
    match v[field].as_str() {
        Some(t) if !t.trim().is_empty() => Ok(t.to_string()),
        _ => Err(ApiError(StatusCode::BAD_REQUEST, format!("{field} required"))),
    }
}

/// One Claude session's view; `{"state": "none"}` when there is none. Poll it.
async fn acp_get(State(s): State<Arc<AppState>>, Path(key): Path<String>) -> ApiResult {
    Ok(Json(blocking(move || s.acp.view(&key)).await?))
}

#[derive(serde::Deserialize)]
struct ThreadQuery {
    before: Option<i64>,
    limit: Option<usize>,
}

/// A session's stored turns, newest first: `{"turns": [...], "more": bool}`. `?before=` is a turn id to page from,
/// `?limit=` defaults to 50 (at most 200). Empty for a session that never ran.
async fn acp_thread(
    State(s): State<Arc<AppState>>,
    Path(key): Path<String>,
    axum::extract::Query(q): axum::extract::Query<ThreadQuery>,
) -> ApiResult {
    Ok(Json(blocking(move || s.acp.thread(&s.ctx.db()?, &key, q.before, q.limit)).await?))
}

/// A session's route: `{"nodes": [...], "edges": [...]}`, empty for a session that never ran (see `route::for_key`).
async fn acp_route(State(s): State<Arc<AppState>>, Path(key): Path<String>) -> ApiResult {
    Ok(Json(blocking(move || Ok(json!(crate::route::for_key(&s.ctx.db()?, &key)?))).await?))
}

/// A session's notes: `{"notes": [...]}` by id, empty for an unknown key.
async fn acp_notes(State(s): State<Arc<AppState>>, Path(key): Path<String>) -> ApiResult {
    Ok(Json(blocking(move || Ok(json!({"notes": crate::notes::list(&s.ctx.db()?, &key)?}))).await?))
}

/// `{prompt?, minutes?}`: starts (or resumes) the session. A fresh ticket session works on its ticket at once;
/// `minutes` is the round length the quest giver (`quest:<project>`) plans for. 409 when a tmux session has the ticket.
async fn acp_start(State(s): State<Arc<AppState>>, Path(key): Path<String>, body: Bytes) -> ApiResult {
    let v = body_json(&body)?;
    let args = crate::acp::StartArgs {
        prompt: v["prompt"].as_str().filter(|p| !p.trim().is_empty()).map(String::from),
        minutes: v["minutes"].as_f64(),
        resume_only: false,
        focus: vec![],
        shown: shown(&v),
        briefing: false,
    };
    Ok(Json(s.acp.start(&key, args).await?))
}

/// `{text}`: a user turn; 409 while one runs. Brings a session back after a daemon restart.
async fn acp_prompt(State(s): State<Arc<AppState>>, Path(key): Path<String>, body: Bytes) -> ApiResult {
    let v = body_json(&body)?;
    let text = required(&v, "text")?;
    Ok(Json(s.acp.prompt_shown(&key, &text, shown(&v)).await?))
}

/// `shown`: what the chat shows for a turn whose text carries a briefing.
fn shown(v: &Value) -> Option<String> {
    v["shown"].as_str().filter(|t| !t.trim().is_empty()).map(String::from)
}

/// `{optionId}`: answers the pending permission request with one of its options.
async fn acp_permission(State(s): State<Arc<AppState>>, Path(key): Path<String>, body: Bytes) -> ApiResult {
    let option = required(&body_json(&body)?, "optionId")?;
    Ok(Json(s.acp.permission(&key, &option).await?))
}

async fn acp_cancel(State(s): State<Arc<AppState>>, Path(key): Path<String>) -> ApiResult {
    Ok(Json(s.acp.cancel(&key).await?))
}

/// `{project}`: restarts the session fresh in the ticket's (new) repo, in the background, so the caller (often
/// a CLI inside that very session) may die meanwhile.
async fn acp_relaunch(State(s): State<Arc<AppState>>, Path(key): Path<String>, body: Bytes) -> ApiResult {
    let project = body_json(&body)?["project"].as_str().unwrap_or_default().to_string();
    let (ctx, hub) = (s.ctx.clone(), s.acp.clone());
    tokio::task::spawn_blocking(move || {
        if let Err(e) = crate::acp::fights::restart(&ctx, &hub, &key, &project) {
            eprintln!("relaunch {key}: {e:#}");
        }
    });
    Ok(Json(json!({"ok": true})))
}

/// Kills the agent; the session stays resumable.
async fn acp_stop(State(s): State<Arc<AppState>>, Path(key): Path<String>) -> ApiResult {
    s.acp.stop(&key);
    Ok(Json(blocking(move || s.acp.view(&key)).await?))
}

async fn state_route(State(s): State<Arc<AppState>>) -> ApiResult {
    Ok(Json(blocking(move || state(&s.ctx)).await?))
}

/// Everything a frontend needs to draw the queue in one read.
pub fn state(ctx: &Ctx) -> anyhow::Result<Value> {
    let conn = ctx.db()?;
    let where_ = ctx.tmux.list_panes();
    let now = now_ms();
    let sessions: Vec<Value> = crate::db::rows(&conn, "SELECT * FROM sessions ORDER BY started DESC", [])?
        .into_iter()
        .map(|mut s| {
            let recent = s["ended"].as_str().is_none_or(|e| ms_from_iso(e).is_some_and(|m| now - m < 86_400_000));
            s["git"] = if recent {
                summary::git_info(
                    s["id"].as_str().unwrap_or(""),
                    s["cwd"].as_str().unwrap_or(""),
                    s["head_start"].as_str(),
                )
            } else {
                Value::Null
            };
            s
        })
        .collect();
    Ok(json!({
        "tickets": tickets::all(&conn)?,
        "sessions": sessions,
        "where": where_,
        "events": crate::db::rows(&conn, "SELECT * FROM events ORDER BY at, id", [])?,
        "repos": crate::db::rows(&conn, "SELECT * FROM repos ORDER BY name", [])?,
        "ready": tickets::ready(&conn, None)?.iter().map(|t| &t.key).collect::<Vec<_>>(),
        "panes": where_.keys().collect::<Vec<_>>(),
        "windows": crate::panes::windows(&ctx.tmux),
    }))
}

/// The live tmux pane of a session id or a ticket key.
fn pane_for(ctx: &Ctx, id: &str) -> anyhow::Result<Option<PaneRef>> {
    let conn = ctx.db()?;
    let sid = match tickets::find(&conn, id)? {
        Some(t) if t.session.is_some() => t.session.unwrap_or_default(),
        _ => id.to_string(),
    };
    Ok(sessions::live_pane(&conn, &ctx.tmux, &sid))
}

async fn pane_screen(State(s): State<Arc<AppState>>, Path(sid): Path<String>) -> ApiResult {
    blocking(move || {
        let screen = match pane_for(&s.ctx, &sid)? {
            Some(p) => Some(s.ctx.tmux.capture(&p, false, Some(60))?.trim_end().to_string()),
            None => None,
        };
        Ok(json!({"screen": screen}))
    })
    .await
    .map(Json)
}

async fn pane_send(State(s): State<Arc<AppState>>, Path(sid): Path<String>, Json(body): Json<Value>) -> ApiResult {
    blocking(move || {
        let pane = pane_for(&s.ctx, &sid)?.ok_or(prompt::SendRefused::NoPane)?;
        let screen = TmuxPane { tmux: &s.ctx.tmux, pane };
        if let Some(text) = body["text"].as_str().filter(|t| !t.is_empty()) {
            prompt::send_text(&screen, text, prompt::vim_mode(&s.ctx.claude_settings), &Timing::default())?;
        }
        let keys: Vec<String> = body["keys"]
            .as_array()
            .map(|k| k.iter().filter_map(|k| k.as_str().map(String::from)).collect())
            .unwrap_or_default();
        prompt::send_keys(&screen, &keys)?;
        Ok(json!({"ok": true}))
    })
    .await
    .map(Json)
}

/// Serves until the process ends. Also refreshes the SSE digest every second and the call info every 5 minutes.
pub async fn serve(state: Arc<AppState>, listener: tokio::net::TcpListener) -> anyhow::Result<()> {
    // Create and migrate the database once, before the tick and the first request open it concurrently.
    state.ctx.db()?;
    state.acp.recover()?;
    let st = state.clone();
    tokio::spawn(async move {
        let mut t = tokio::time::interval(std::time::Duration::from_secs(1));
        loop {
            t.tick().await;
            let st = st.clone();
            let _ = tokio::task::spawn_blocking(move || {
                st.expire();
                st.tick();
            })
            .await;
        }
    });
    let st = state.clone();
    tokio::spawn(async move {
        let mut t = tokio::time::interval(std::time::Duration::from_secs(300));
        loop {
            t.tick().await;
            let st = st.clone();
            let _ = tokio::task::spawn_blocking(move || {
                let fresh = crate::palaver::calls(&st.ctx.palaver_bin, &st.ctx.coach_file);
                if let Ok(mut g) = st.ctx.calls.lock() {
                    *g = fresh;
                }
            })
            .await;
        }
    });
    axum::serve(listener, router(state)).await?;
    Ok(())
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::db::tempdir::Dir;
    use crate::tmux::Tmux;
    use axum::body::Body;
    use axum::http::Request;
    use http_body_util::BodyExt;
    use tower::ServiceExt;

    fn app(tag: &str) -> (Dir, Arc<AppState>, Router) {
        let d = Dir::new();
        let state = AppState::new(Ctx::for_test(d.path(), Tmux::private(tag)));
        let r = router(state.clone());
        (d, state, r)
    }

    pub(crate) fn req(method: &str, uri: &str, host: Option<&str>, tk: bool, body: &str) -> Request<Body> {
        let mut b = Request::builder().method(method).uri(uri);
        if let Some(h) = host {
            b = b.header("host", h);
        }
        if tk {
            b = b.header("x-tk", "1");
        }
        b.header("content-type", "application/json").body(Body::from(body.to_string())).unwrap()
    }

    pub(crate) async fn send(r: &Router, rq: Request<Body>) -> (StatusCode, Value) {
        let res = r.clone().oneshot(rq).await.unwrap();
        let status = res.status();
        let bytes = res.into_body().collect().await.unwrap().to_bytes();
        (status, serde_json::from_slice(&bytes).unwrap_or(Value::Null))
    }

    #[tokio::test]
    async fn rejects_foreign_hosts_and_unguarded_writes() {
        let (_d, _s, r) = app("http-guard");
        for host in [
            None,
            Some("evil.example.com"),
            Some("localhost.evil.com:80"),
            Some("localhost"),
            Some("127.0.0.1.evil:1"),
            Some("example.com:4747"),
        ] {
            let (st, body) = send(&r, req("GET", "/api/summary", host, false, "")).await;
            assert_eq!(st, StatusCode::FORBIDDEN, "{host:?}");
            assert_eq!(body["error"], "bad host");
        }
        let (st, body) = send(&r, req("POST", "/api/tools/settings.get", Some("localhost:4747"), false, "{}")).await;
        assert_eq!((st, body["error"].as_str()), (StatusCode::FORBIDDEN, Some("missing x-tk header")));
        let (st, _) = send(&r, req("POST", "/api/tools/settings.get", Some("localhost:4747"), true, "{}")).await;
        assert_eq!(st, StatusCode::OK);
        let (st, _) = send(&r, req("GET", "/api/summary", Some("127.0.0.1:4747"), false, "")).await;
        assert_eq!(st, StatusCode::OK, "GET needs no x-tk");
    }

    #[tokio::test]
    async fn serves_tools_summary_state_and_errors() {
        let (_d, s, r) = app("http-tools");
        let h = Some("localhost:1");
        let (st, tools) = send(&r, req("GET", "/api/tools", h, false, "")).await;
        assert_eq!(st, StatusCode::OK);
        assert!(tools
            .as_array()
            .unwrap()
            .iter()
            .any(|t| t["name"] == "ticket.for_change" && t["params"]["branch"].is_string()));
        let conn = s.ctx.db().unwrap();
        tickets::create(
            &conn,
            tickets::NewTicket {
                repo: "demo".into(),
                title: "first".into(),
                project: Some("P".into()),
                ..Default::default()
            },
        )
        .unwrap();
        let (_, sum) = send(&r, req("GET", "/api/summary", h, false, "")).await;
        assert_eq!(sum["ready"][0]["key"], "DEM-1");
        assert!(sum["focus"].is_object() && sum["calls"].is_object());
        let (_, state) = send(&r, req("GET", "/api/state", h, false, "")).await;
        assert_eq!(state["tickets"][0]["key"], "DEM-1");
        assert_eq!(state["ready"], json!(["DEM-1"]));
        assert!(state["sessions"].is_array() && state["where"].is_object());
        let (st, ov) = send(&r, req("POST", "/api/tools/project.overview", h, true, r#"{"project":"P"}"#)).await;
        assert_eq!((st, ov["todo"][0]["key"].as_str()), (StatusCode::OK, Some("DEM-1")));
        let (st, e) = send(&r, req("POST", "/api/tools/project.overview", h, true, r#"{"project":"nope"}"#)).await;
        assert_eq!((st, e["error"].as_str()), (StatusCode::BAD_REQUEST, Some("no project nope")));
        let (st, _) = send(&r, req("POST", "/api/tools/nope.nothing", h, true, "{}")).await;
        assert_eq!(st, StatusCode::NOT_FOUND);
        let (st, _) = send(&r, req("POST", "/api/tools/settings.get", h, true, "{not json")).await;
        assert_eq!(st, StatusCode::BAD_REQUEST);
        let (st, hb) = send(&r, req("GET", "/api/health", h, false, "")).await;
        assert_eq!((st, hb["pid"].as_u64()), (StatusCode::OK, Some(std::process::id() as u64)));
        assert_eq!(hb["build"], crate::util::build_id());
    }

    #[tokio::test]
    async fn board_and_ingest_routes_map_errors_to_statuses() {
        let (_d, s, r) = app("http-board");
        let h = Some("localhost:1");
        let body = r#"{"source":"secretary","items":[{"ext_id":"n1","title":"mail","account":"PSA","project":"X","due":"2026-12-05"}]}"#;
        let (st, _) = send(&r, req("POST", "/api/ingest", h, false, body)).await;
        assert_eq!(st, StatusCode::FORBIDDEN, "guarded like every write");
        let (st, b) = send(&r, req("POST", "/api/ingest", h, true, body)).await;
        assert_eq!((st, b["ingested"].as_u64()), (StatusCode::OK, Some(1)));
        let (st, b) =
            send(&r, req("POST", "/api/ingest", h, true, r#"{"source":"secretary","items":[{"title":"x"}]}"#)).await;
        assert_eq!((st, b["error"].as_str().unwrap().contains("ext_id required")), (StatusCode::BAD_REQUEST, true));
        let (st, _) = send(&r, req("POST", "/api/ingest", h, true, r#"{"items":[]}"#)).await;
        assert_eq!(st, StatusCode::BAD_REQUEST);
        let (st, board) = send(&r, req("GET", "/api/board", h, false, "")).await;
        assert_eq!(st, StatusCode::OK);
        assert_eq!(board["accounts"][0]["projects"][0]["items"][0]["ref"], "secretary:n1");
        assert!(board["rev"].is_string() && board["stats"]["level"] == 1);
        let (st, b) = send(&r, req("POST", "/api/tools/item.done", h, true, r#"{"ref":"secretary:nope"}"#)).await;
        assert_eq!((st, b["error"].as_str()), (StatusCode::NOT_FOUND, Some("no item secretary:nope")));
        let (st, _) = send(&r, req("POST", "/api/tools/ticket.close", h, true, r#"{"key":"NOPE-1"}"#)).await;
        assert_eq!(st, StatusCode::NOT_FOUND);
        let (st, _) = send(&r, req("POST", "/api/tools/item.done", h, true, "{}")).await;
        assert_eq!(st, StatusCode::BAD_REQUEST);
        let (st, b) = send(&r, req("POST", "/api/tools/item.done", h, true, r#"{"ref":"secretary:n1"}"#)).await;
        assert_eq!((st, b["earned"].as_i64()), (StatusCode::OK, Some(10)));
        let (_, board) = send(&r, req("GET", "/api/board", h, false, "")).await;
        assert_eq!(board["stats"]["xp"], 10);
        drop(s);
    }

    #[tokio::test]
    async fn outbox_routes_list_ack_and_guard_status() {
        let (_d, s, r) = app("http-outbox");
        let h = Some("localhost:1");
        let ing = |st: &str| {
            format!(r#"{{"source":"secretary","items":[{{"ext_id":"n1","title":"mail","status":"{st}"}}]}}"#)
        };
        send(&r, req("POST", "/api/ingest", h, true, &ing("todo"))).await;
        let (st, _) = send(&r, req("POST", "/api/tools/item.done", h, true, r#"{"ref":"secretary:n1"}"#)).await;
        assert_eq!(st, StatusCode::OK);
        let (st, b) = send(&r, req("GET", "/api/outbox?source=secretary", h, false, "")).await;
        assert_eq!((st, b.as_array().unwrap().len(), b[0]["op"].as_str()), (StatusCode::OK, 1, Some("done")));
        assert_eq!(b[0]["payload"]["previous"], "todo");
        let (_, b2) = send(&r, req("GET", "/api/outbox?source=other", h, false, "")).await;
        assert_eq!(b2, json!([]));
        let (st, _) = send(&r, req("GET", "/api/outbox", Some("evil.example.com"), false, "")).await;
        assert_eq!(st, StatusCode::FORBIDDEN, "host guard");
        let id = b[0]["id"].as_i64().unwrap();
        let body = format!(r#"{{"ids":[{id},9999]}}"#);
        let (st, _) = send(&r, req("POST", "/api/outbox/ack", h, false, &body)).await;
        assert_eq!(st, StatusCode::FORBIDDEN, "ack needs x-tk");
        // pending: a stale ingest keeps the local status
        send(&r, req("POST", "/api/ingest", h, true, &ing("todo"))).await;
        let st: String = s.ctx.db().unwrap().query_row("SELECT status FROM items", [], |x| x.get(0)).unwrap();
        assert_eq!(st, "done");
        let (st, b) = send(&r, req("POST", "/api/outbox/ack", h, true, &body)).await;
        assert_eq!((st, b["acked"].as_i64()), (StatusCode::OK, Some(1)), "unknown id ignored");
        let (_, b) = send(&r, req("POST", "/api/outbox/ack", h, true, &body)).await;
        assert_eq!(b["acked"], 0, "idempotent");
        for bad in [r#"{}"#, r#"{"ids":"1"}"#, r#"{"ids":[1,"x"]}"#] {
            let (st, _) = send(&r, req("POST", "/api/outbox/ack", h, true, bad)).await;
            assert_eq!(st, StatusCode::BAD_REQUEST, "{bad}");
        }
        send(&r, req("POST", "/api/ingest", h, true, &ing("todo"))).await;
        let st: String = s.ctx.db().unwrap().query_row("SELECT status FROM items", [], |x| x.get(0)).unwrap();
        assert_eq!(st, "todo", "overwritten after the ack");
        let (_, b) = send(&r, req("GET", "/api/outbox", h, false, "")).await;
        assert_eq!(b, json!([]));
    }

    #[tokio::test]
    async fn focus_routes_and_the_expiry_tick() {
        let d = crate::db::tempdir::Dir::new();
        let mut ctx = Ctx::for_test(d.path(), Tmux::private("http-focus"));
        let now = Arc::new(std::sync::atomic::AtomicI64::new(1_796_000_000_000));
        let n = now.clone();
        ctx.clock = Arc::new(move || n.load(std::sync::atomic::Ordering::SeqCst));
        let s = AppState::new(ctx);
        let r = router(s.clone());
        let h = Some("localhost:1");
        let (st, b) =
            send(&r, req("POST", "/api/tools/round.start", h, true, r#"{"planned_min":10,"lineup":["A-1"]}"#)).await;
        assert_eq!((st, b["block"]["planned_min"].as_i64()), (StatusCode::OK, Some(10)));
        let (_, board) = send(&r, req("GET", "/api/board", h, false, "")).await;
        assert_eq!(
            (board["focus"]["active"]["remaining_s"].as_i64(), board["round"]["lineup"][0]["key"].as_str()),
            (Some(600), Some("A-1"))
        );
        now.fetch_add(11 * 60_000, std::sync::atomic::Ordering::SeqCst);
        s.expire();
        let (_, hist) = send(&r, req("GET", "/api/focus/history?limit=5", h, false, "")).await;
        assert_eq!((hist[0]["outcome"].as_str(), hist[0]["round"].as_i64()), (Some("completed"), Some(1)));
        let (st, rounds) = send(&r, req("GET", "/api/rounds", h, false, "")).await;
        assert_eq!(
            (st, rounds[0]["outcome"].as_str(), rounds[0]["lineup"][0]["key"].as_str()),
            (StatusCode::OK, Some("completed"), Some("A-1"))
        );
        let (_, board) = send(&r, req("GET", "/api/board", h, false, "")).await;
        assert!(board["round"].is_null() && board["focus"]["active"].is_null());
        assert_eq!(board["focus"]["last"]["outcome"], "completed");
        let (st, e) = send(&r, req("POST", "/api/tools/round.finish", h, true, r#"{"outcome":"completed"}"#)).await;
        assert_eq!((st, e["error"].as_str()), (StatusCode::NOT_FOUND, Some("no active round")));
        let (st, _) = send(&r, req("POST", "/api/tools/focus.start", h, false, r#"{"planned_min":5}"#)).await;
        assert_eq!(st, StatusCode::FORBIDDEN);
    }

    #[test]
    fn typed_errors_map_to_404_and_409() {
        let status = |e: anyhow::Error| ApiError::from(e).0;
        assert_eq!(status(crate::util::NotFound("x".into()).into()), StatusCode::NOT_FOUND);
        assert_eq!(status(crate::util::Conflict("x".into()).into()), StatusCode::CONFLICT);
        assert_eq!(status(anyhow::anyhow!("x").context("more")), StatusCode::BAD_REQUEST);
        assert_eq!(status(anyhow::Error::from(crate::util::Conflict("x".into())).context("ctx")), StatusCode::CONFLICT);
    }

    #[tokio::test]
    async fn pane_endpoints_report_missing_panes() {
        let (_d, _s, r) = app("http-pane");
        let h = Some("localhost:1");
        let (st, b) = send(&r, req("GET", "/api/pane/unknown", h, false, "")).await;
        assert_eq!((st, b["screen"].is_null()), (StatusCode::OK, true));
        let (st, b) = send(&r, req("POST", "/api/pane/unknown/send", h, true, r#"{"text":"hi"}"#)).await;
        assert_eq!((st, b["error"].as_str()), (StatusCode::BAD_REQUEST, Some("no live tmux pane for this session")));
    }

    #[tokio::test]
    async fn pane_send_refuses_a_draft_through_a_real_pane() {
        let Some(g) = crate::tmux::testutil::guard() else { return };
        let d = Dir::new();
        let ctx = Ctx::for_test(d.path(), g.0.clone());
        let fixtures = format!("{}/tests/fixtures/prompt", env!("CARGO_MANIFEST_DIR"));
        crate::panes::adhd_window(&g.0, "W", "/tmp", &[], &format!("cat {fixtures}/draft.txt; sleep 30")).unwrap();
        let id = g.0.run(crate::tmux::Server::Adhd, &["list-panes", "-t", "=adhd:W", "-F", "#{pane_id}"]).unwrap();
        let conn = ctx.db().unwrap();
        conn.execute(
            "INSERT INTO sessions(id,repo,cwd,tmux_pane,state) VALUES('s1','r','/tmp',?, 'turn')",
            [format!("adhd:{id}")],
        )
        .unwrap();
        let r = router(AppState::new(ctx));
        assert!(crate::tmux::testutil::wait_until(|| g
            .0
            .capture(&PaneRef::adhd(&id), false, None)
            .unwrap()
            .contains("login bug")));
        let (st, b) =
            send(&r, req("POST", "/api/pane/s1/send", Some("localhost:1"), true, r#"{"text":"continue"}"#)).await;
        assert_eq!(st, StatusCode::BAD_REQUEST);
        assert!(b["error"].as_str().unwrap().contains("fix the login bug"), "{b}");
        let (_, screen) = send(&r, req("GET", "/api/pane/s1", Some("localhost:1"), false, "")).await;
        assert!(screen["screen"].as_str().unwrap().contains("fix the login bug"));
        let (st, b) = send(&r, req("POST", "/api/pane/s1/send", Some("localhost:1"), true, r#"{"keys":["x"]}"#)).await;
        assert_eq!((st, b["error"].as_str()), (StatusCode::BAD_REQUEST, Some("unsupported key x")));
    }

    async fn next_event(body: &mut Body) -> String {
        let f = tokio::time::timeout(std::time::Duration::from_secs(2), body.frame()).await.unwrap().unwrap().unwrap();
        String::from_utf8_lossy(&f.into_data().unwrap()).into_owned()
    }

    #[tokio::test]
    async fn notes_are_listed_by_id_and_an_unknown_key_has_none() {
        let (_d, s, r) = app("http-notes");
        crate::notes::add(&s.ctx.db().unwrap(), "A-1", "Fast", &json!([])).unwrap();
        let (st, b) = send(&r, req("GET", "/api/acp/A-1/notes", Some("localhost:4747"), false, "")).await;
        assert_eq!((st, b["notes"][0]["title"].as_str()), (StatusCode::OK, Some("Fast")));
        let (_, b) = send(&r, req("GET", "/api/acp/NOPE/notes", Some("localhost:4747"), false, "")).await;
        assert_eq!(b, json!({"notes": []}));
    }

    #[tokio::test]
    async fn stream_sends_on_connect_and_when_the_summary_changes() {
        let (_d, s, r) = app("http-sse");
        let res = r.clone().oneshot(req("GET", "/api/stream", Some("localhost:1"), false, "")).await.unwrap();
        assert_eq!(res.headers()["content-type"], "text/event-stream");
        let mut body = res.into_body();
        let first = next_event(&mut body).await;
        assert!(first.starts_with("event: summary\ndata: {"), "{first}");
        s.tick(); // first digest
        assert!(next_event(&mut body).await.contains("\"ready\":[]"));
        s.tick(); // unchanged: nothing is sent
        let conn = s.ctx.db().unwrap();
        tickets::create(
            &conn,
            tickets::NewTicket { repo: "demo".into(), title: "new work".into(), ..Default::default() },
        )
        .unwrap();
        s.tick();
        assert!(next_event(&mut body).await.contains("new work"));
    }
}
