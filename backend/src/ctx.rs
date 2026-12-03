//! Everything a tool needs from the outside world, so tests can point it at temp files and private tmux sockets.
use crate::tmux::Tmux;
use crate::{paths, tickets};
use anyhow::Result;
use rusqlite::Connection;
use serde_json::{json, Value};
use std::path::PathBuf;
use std::sync::{Arc, Mutex, Weak};

#[derive(Clone)]
pub struct Ctx {
    pub db_path: PathBuf,
    pub tmux: Tmux,
    pub palaver_bin: PathBuf,
    pub context_dir: PathBuf,
    pub claude_settings: PathBuf,
    pub coach_file: PathBuf,
    /// How Claude sessions should invoke the CLI (an absolute path).
    pub exe: String,
    /// Latest call and coach baseline; the daemon refreshes it, other processes see the baseline only.
    pub calls: Arc<Mutex<Value>>,
    /// Epoch milliseconds; tests replace it to control "now".
    pub clock: Arc<dyn Fn() -> i64 + Send + Sync>,
    /// The daemon's ACP host. Empty in every other process (the CLI, the TUI, hooks), where `hub()` fails; only
    /// the daemon hosts Claude sessions. Weak so a hub and its context do not keep each other alive.
    pub acp: Arc<Mutex<Weak<crate::acp::Hub>>>,
}

impl Ctx {
    pub fn from_env() -> Self {
        let coach_file = paths::coach_baseline();
        Ctx {
            db_path: paths::db_path(),
            tmux: Tmux::system(),
            palaver_bin: paths::palaver_bin(),
            context_dir: paths::context_dir(),
            claude_settings: paths::claude_settings(),
            calls: Arc::new(Mutex::new(json!({"last": null, "baseline": crate::palaver::coach_baseline(&coach_file)}))),
            coach_file,
            clock: Arc::new(crate::util::now_ms),
            acp: Default::default(),
            exe: std::env::current_exe().map(|p| p.to_string_lossy().into_owned()).unwrap_or_else(|_| "cockpit".into()),
        }
    }

    /// A context rooted in `dir` with a private tmux pair; the Palaver binary defaults to a missing path.
    pub fn for_test(dir: &std::path::Path, tmux: Tmux) -> Self {
        Ctx {
            db_path: dir.join("cockpit.db"),
            tmux,
            palaver_bin: dir.join("no-palaver"),
            context_dir: dir.join("context"),
            claude_settings: dir.join("claude-settings.json"),
            coach_file: dir.join("coach.json"),
            exe: "cockpit".into(),
            calls: Arc::new(Mutex::new(json!({"last": null, "baseline": null}))),
            clock: Arc::new(crate::util::now_ms),
            acp: Default::default(),
        }
    }

    pub fn now(&self) -> i64 {
        (self.clock)()
    }

    /// The ACP host of the daemon this context belongs to.
    pub fn hub(&self) -> Result<Arc<crate::acp::Hub>> {
        crate::acp::lock(&self.acp)
            .upgrade()
            .ok_or_else(|| anyhow::anyhow!("Claude sessions are hosted by the cockpit daemon; this process has none"))
    }

    pub fn db(&self) -> Result<Connection> {
        crate::db::open(&self.db_path)
    }

    pub fn repo_path(&self, conn: &Connection, repo: &str) -> Result<Option<String>> {
        tickets::repo_path(conn, repo)
    }
}
