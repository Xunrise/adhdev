//! `adhd install` / `adhd uninstall`: tmux config, launchd agent and the global Claude hooks.
//! Idempotent; every step says what it changed. Everything derives from `HOME`, so tests run on a temp one.
use crate::cli::switch;
use crate::daemon::{self, LABEL};
use crate::{paths, tui, util};
use anyhow::{anyhow, bail, Context, Result};
use serde_json::{json, Map, Value};
use std::path::Path;

pub const HOOK_EVENTS: [&str; 7] =
    ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Notification", "Stop", "SessionEnd"];
const PLIST: &str = include_str!("../assets/io.adhdev.daemon.plist");
const PROTO_HOOK: &str = "ticket-cockpit-proto/tk.mjs hook";
const HOOK_TIMEOUT: i64 = 5;

fn is_proto(cmd: &str) -> bool {
    cmd.contains(PROTO_HOOK)
}

/// `<anything>/cockpit hook`, the hook of the product's former name.
fn is_cockpit(cmd: &str) -> bool {
    let mut words = cmd.split_whitespace().rev();
    words.next() == Some("hook")
        && words.next().is_some_and(|p| p.trim_matches('\'').rsplit('/').next() == Some("cockpit"))
}

/// `<anything>/adhd hook`, the same test the connections tab uses.
fn is_adhd(cmd: &str) -> bool {
    let mut words = cmd.split_whitespace().rev();
    words.next() == Some("hook")
        && words.next().is_some_and(|p| p.trim_matches('\'').rsplit('/').next() == Some("adhd"))
}

fn quote(s: &str) -> String {
    if s.chars().all(|c| c.is_ascii_alphanumeric() || "/._-+@:~".contains(c)) {
        s.to_string()
    } else {
        format!("'{}'", s.replace('\'', r"'\''"))
    }
}

fn indent_of(text: &str) -> String {
    text.lines()
        .skip(1)
        .find(|l| l.starts_with([' ', '\t']))
        .map_or("  ".into(), |l| l.chars().take_while(|c| *c == ' ' || *c == '\t').collect())
}

fn render(v: &Value, original: &str) -> Result<String> {
    let mut buf = Vec::new();
    let indent = indent_of(original);
    let fmt = serde_json::ser::PrettyFormatter::with_indent(indent.as_bytes());
    serde::Serialize::serialize(v, &mut serde_json::Serializer::with_formatter(&mut buf, fmt))?;
    let mut s = String::from_utf8(buf)?;
    // a file that spells non-ASCII as \uXXXX (and has none raw) keeps doing so, so untouched lines stay byte-identical
    if original.is_ascii() && original.contains("\\u") {
        s = s.chars().fold(String::new(), |mut o, c| {
            if c.is_ascii() {
                o.push(c);
            } else {
                for u in c.encode_utf16(&mut [0; 2]) {
                    o += &format!("\\u{u:04x}");
                }
            }
            o
        });
    }
    if original.ends_with('\n') || original.is_empty() {
        s.push('\n');
    }
    Ok(s)
}

fn hook_entry(cmd: &str) -> Value {
    json!({"hooks": [{"type": "command", "command": cmd, "timeout": HOOK_TIMEOUT}]})
}

/// Visits every hook object of an event's groups; `f` returns false to remove it. Empty groups go with it.
fn retain_hooks(groups: &mut Vec<Value>, mut f: impl FnMut(&mut Map<String, Value>) -> bool) -> bool {
    let mut touched = false;
    for g in groups.iter_mut() {
        if let Some(hs) = g.get_mut("hooks").and_then(Value::as_array_mut) {
            let before = hs.len();
            hs.retain_mut(|h| h.as_object_mut().is_none_or(&mut f));
            touched |= hs.len() != before;
        }
    }
    let before = groups.len();
    groups.retain(|g| g.get("hooks").and_then(Value::as_array).is_none_or(|h| !h.is_empty()));
    touched || groups.len() != before
}

/// The settings text after installing ADHDev hook on every event, plus a line per event.
pub fn install_hooks(text: &str, exe: &str) -> Result<(String, Vec<String>)> {
    let cmd = format!("{} hook", quote(exe));
    let mut root: Value = if text.trim().is_empty() { json!({}) } else { serde_json::from_str(text)? };
    let obj = root.as_object_mut().ok_or_else(|| anyhow!("settings.json is not a JSON object"))?;
    let hooks = obj.entry("hooks").or_insert_with(|| json!({}));
    let hooks = hooks.as_object_mut().ok_or_else(|| anyhow!("\"hooks\" in settings.json is not an object"))?;
    let mut lines = vec![];
    for ev in HOOK_EVENTS {
        let groups = hooks.entry(ev).or_insert_with(|| json!([]));
        let groups = groups.as_array_mut().ok_or_else(|| anyhow!("hooks.{ev} is not an array"))?;
        let mut have = false; // an ADHDev hook is already kept for this event
        let (mut replaced, mut renamed, mut updated, mut dropped) = (0, 0, false, 0);
        // pass 1: existing adhd entries (fix their command, drop duplicates)
        retain_hooks(groups, |h| {
            if !h.get("command").and_then(Value::as_str).is_some_and(is_adhd) {
                return true;
            }
            if have {
                dropped += 1;
                return false;
            }
            have = true;
            if h.get("command").and_then(Value::as_str) != Some(&cmd) || h.get("timeout") != Some(&json!(HOOK_TIMEOUT))
            {
                h.insert("command".into(), cmd.clone().into());
                h.insert("timeout".into(), HOOK_TIMEOUT.into());
                updated = true;
            }
            true
        });
        // pass 2: prototype and legacy cockpit entries become ADHDev entry (first one, in place) or vanish
        retain_hooks(groups, |h| {
            let old = h.get("command").and_then(Value::as_str).unwrap_or("");
            if is_cockpit(old) {
                renamed += 1;
            } else if is_proto(old) {
                replaced += 1;
            } else {
                return true;
            }
            if have {
                return false;
            }
            have = true;
            h.insert("command".into(), cmd.clone().into());
            h.insert("timeout".into(), HOOK_TIMEOUT.into());
            true
        });
        let mut notes = vec![];
        if replaced > 0 {
            notes.push(format!("replaced {replaced} prototype tk.mjs hook(s)"));
        }
        if renamed > 0 {
            notes.push(format!("replaced {renamed} legacy cockpit hook(s)"));
        }
        if updated {
            notes.push("updated the command".into());
        }
        if dropped > 0 {
            notes.push(format!("removed {dropped} duplicate(s)"));
        }
        if !have {
            groups.push(hook_entry(&cmd));
            notes.push("added".into());
        }
        lines.push(if notes.is_empty() {
            format!("hooks.{ev}: unchanged")
        } else {
            format!("hooks.{ev}: {}", notes.join(", "))
        });
    }
    Ok((render(&root, text)?, lines))
}

/// The settings text without any adhd hook, plus a line per touched event.
pub fn remove_hooks(text: &str) -> Result<(String, Vec<String>)> {
    let mut root: Value = if text.trim().is_empty() { json!({}) } else { serde_json::from_str(text)? };
    let mut lines = vec![];
    if let Some(hooks) = root.get_mut("hooks").and_then(Value::as_object_mut) {
        let mut emptied = vec![];
        for (ev, groups) in hooks.iter_mut() {
            let Some(groups) = groups.as_array_mut() else { continue };
            let mut n = 0;
            if retain_hooks(groups, |h| {
                let hit = h.get("command").and_then(Value::as_str).is_some_and(is_adhd);
                n += hit as usize;
                !hit
            }) {
                lines.push(format!("hooks.{ev}: removed {n} adhd hook(s)"));
                if groups.is_empty() {
                    emptied.push(ev.clone());
                }
            }
        }
        for ev in emptied {
            hooks.shift_remove(&ev);
        }
    }
    Ok((render(&root, text)?, lines))
}

/// The daemon's launchd PATH: the fixed system one, plus where claude, tmux, git and wishlang sit on the installing
/// shell's `shell_path` and `~/.local/bin`, without duplicates.
fn daemon_path(home: &Path, shell_path: &str) -> String {
    let mut dirs: Vec<String> = [".cargo/bin"].iter().map(|d| home.join(d).display().to_string()).collect();
    dirs.extend("/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin".split(':').map(String::from));
    for tool in ["claude", "tmux", "git", "wishlang"] {
        dirs.extend(shell_path.split(':').filter(|d| d.starts_with('/') && Path::new(d).join(tool).is_file()).map(String::from));
    }
    dirs.push(home.join(".local/bin").display().to_string());
    let mut seen = std::collections::HashSet::new();
    dirs.retain(|d| seen.insert(d.clone()));
    dirs.join(":")
}

fn plist(exe: &str) -> String {
    let esc = |s: &str| s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;");
    let home = paths::home();
    let path = daemon_path(&home, &std::env::var("PATH").unwrap_or_default());
    PLIST
        .replace("@LABEL@", LABEL)
        .replace("@EXE@", &esc(exe))
        .replace("@HOME@", &esc(&home.to_string_lossy()))
        .replace("@PATH@", &esc(&path))
        .replace("@LOG@", &esc(&paths::log_dir().join("daemon.log").to_string_lossy()))
}

fn write_if_changed(path: &Path, content: &str, dry: bool) -> Result<&'static str> {
    let state = match std::fs::read_to_string(path) {
        Ok(old) if old == content => return Ok("unchanged"),
        Ok(_) => "updated",
        Err(_) => "created",
    };
    if !dry {
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        std::fs::write(path, content).with_context(|| format!("write {}", path.display()))?;
    }
    Ok(state)
}

fn say(dry: bool, line: String) {
    println!("{}{line}", if dry { "(dry-run) " } else { "" });
}

/// Backs the file up next to itself, then replaces it atomically.
fn write_settings(path: &Path, new: &str) -> Result<String> {
    let backup = path.with_file_name(format!(
        "{}.adhd-backup-{}",
        path.file_name().map(|n| n.to_string_lossy()).unwrap_or_default(),
        util::now_iso().replace([':', '.'], "-")
    ));
    if path.exists() {
        std::fs::copy(path, &backup)?;
    } else if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = path.with_extension("json.adhd-tmp");
    std::fs::write(&tmp, new)?;
    if let Ok(meta) = std::fs::metadata(path) {
        let _ = std::fs::set_permissions(&tmp, meta.permissions());
    }
    std::fs::rename(&tmp, path)?;
    Ok(backup.display().to_string())
}

fn settings_step(dry: bool, edit: impl Fn(&str) -> Result<(String, Vec<String>)>) -> Result<()> {
    let path = paths::claude_settings();
    let old = std::fs::read_to_string(&path).unwrap_or_default();
    let (new, lines) = edit(&old).with_context(|| format!("{} is not usable, left untouched", path.display()))?;
    for l in &lines {
        say(dry, format!("  {l}"));
    }
    if new == old {
        say(dry, format!("Claude settings {}: unchanged", path.display()));
    } else if dry {
        say(dry, format!("Claude settings {}: would be rewritten (backup alongside)", path.display()));
    } else {
        let backup = write_settings(&path, &new)?;
        println!("Claude settings {}: rewritten, backup {backup}", path.display());
    }
    Ok(())
}

/// The agent binary that hosts the dashboard's Claude sessions, as the user's login shell finds it: launchd's PATH is
/// not the user's, so the daemon gets the absolute path. The shell may print noise; the last absolute path wins.
pub fn resolve_acp_bin(shell: &str) -> Option<String> {
    let out = std::process::Command::new(shell)
        .args(["-lc", "command -v claude-agent-acp"])
        .stdin(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .output()
        .ok()?;
    let text = String::from_utf8_lossy(&out.stdout).into_owned();
    text.lines().rev().map(str::trim).find(|l| l.starts_with('/') && Path::new(l).is_file()).map(String::from)
}

/// Finds `claude-agent-acp` through the login shell and stores its path in the `acp_bin` setting.
fn acp_step(dry: bool) {
    let shell = std::env::var("SHELL").ok().filter(|s| !s.is_empty()).unwrap_or_else(|| "/bin/zsh".into());
    let Some(bin) = resolve_acp_bin(&shell) else {
        say(dry, format!("claude-agent-acp: not found by `{shell} -lc`; `npm i -g @agentclientprotocol/claude-agent-acp`, then run install again"));
        return;
    };
    if dry {
        say(dry, format!("claude-agent-acp: {bin} (would be stored as acp_bin)"));
        return;
    }
    match crate::db::open(&paths::db_path()).and_then(|c| crate::settings::set(&c, "acp_bin", &json!(bin))) {
        Ok(_) => say(dry, format!("claude-agent-acp: {bin} (stored as acp_bin)")),
        Err(e) => say(dry, format!("claude-agent-acp: {bin}, but acp_bin could not be stored: {e:#}")),
    }
}

const LEGACY_LABEL: &str = "io.cockpit.daemon";
/// The tmux socket of the former name; its server is the one whose windows renaming would strand.
const LEGACY_SOCKET: &str = "cockpit";

/// Moves `from` to `to` unless `to` exists (then `from` stays and is reported). Returns where the moved thing is, or
/// would be when `dry`.
fn move_legacy(dry: bool, from: &Path, to: &Path) -> Result<Option<std::path::PathBuf>> {
    if !from.exists() {
        return Ok(None);
    }
    if to.exists() {
        say(dry, format!("legacy {}: left in place, {} already exists", from.display(), to.display()));
        return Ok(None);
    }
    if !dry {
        if let Some(dir) = to.parent() {
            std::fs::create_dir_all(dir)?;
        }
        std::fs::rename(from, to).with_context(|| format!("move {} to {}", from.display(), to.display()))?;
    }
    say(dry, format!("legacy {}: moved to {}", from.display(), to.display()));
    Ok(Some(if dry { from.to_path_buf() } else { to.to_path_buf() }))
}

/// Renames `old` to `new` inside `dir`, same rules as `move_legacy`.
fn rename_inside(dry: bool, dir: &Path, names: &[(&str, &str)]) -> Result<()> {
    for (old, new) in names {
        move_legacy(dry, &dir.join(old), &dir.join(new))?;
    }
    Ok(())
}

/// Windows of a live tmux server on the former socket, if any.
fn legacy_windows() -> usize {
    std::process::Command::new("tmux")
        .args(["-u", "-L", LEGACY_SOCKET, "list-windows", "-a"])
        .stdin(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map_or(0, |o| String::from_utf8_lossy(&o.stdout).lines().filter(|l| !l.trim().is_empty()).count())
}

/// Brings an install of the former name (cockpit) over: agent, data, config, `cargo` symlink. Hooks are handled by
/// `install_hooks`. Refuses while Claude sessions still run on the old tmux socket, unless `force`.
fn migrate_legacy(dry: bool, force: bool, exe: &str) -> Result<()> {
    let n = legacy_windows();
    if n > 0 {
        if !force {
            bail!(
                "{n} window(s) are still open on the old tmux server (tmux -L {LEGACY_SOCKET}): renaming the socket would strand them. \
                 Finish those Claude sessions, or run `adhd install --force` to go ahead anyway"
            );
        }
        say(dry, format!("tmux server -L {LEGACY_SOCKET}: {n} window(s) still open, continuing because of --force"));
    }

    let home = paths::home();
    let old_plist = home.join(format!("Library/LaunchAgents/{LEGACY_LABEL}.plist"));
    if old_plist.exists() {
        let target = format!("{}/{LEGACY_LABEL}", daemon::domain());
        if !dry {
            // not loaded is fine
            let _ = daemon::launchctl(&["bootout", &target]);
            std::fs::remove_file(&old_plist)?;
        }
        say(
            dry,
            format!(
                "legacy launchd agent {LEGACY_LABEL}: booted out (launchctl bootout {target}), {} deleted",
                old_plist.display()
            ),
        );
    }

    if let Some(dir) = move_legacy(dry, &home.join("Library/Application Support/cockpit"), &paths::data_dir())? {
        let names =
            [("cockpit.db", "adhdev.db"), ("cockpit.db-wal", "adhdev.db-wal"), ("cockpit.db-shm", "adhdev.db-shm")];
        rename_inside(dry, &dir, &names)?;
    }
    if let Some(dir) = move_legacy(dry, &home.join(".config/cockpit"), &paths::config_dir())? {
        rename_inside(dry, &dir, &[("cockpit.tmux.conf", "adhdev.tmux.conf")])?;
    }

    let bin = std::env::var_os("CARGO_HOME")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| home.join(".cargo"))
        .join("bin/cockpit");
    if bin.symlink_metadata().is_ok() && !std::fs::read_link(&bin).is_ok_and(|t| t == Path::new(exe)) {
        if !dry {
            std::fs::remove_file(&bin)?;
            std::os::unix::fs::symlink(exe, &bin)?;
        }
        say(dry, format!("legacy {}: replaced by a symlink to {exe}", bin.display()));
    }
    Ok(())
}

pub fn install(dry: bool, force: bool) -> Result<()> {
    let exe = std::env::current_exe()?.to_string_lossy().into_owned();
    let mut failed = None;

    migrate_legacy(dry, force, &exe)?;

    let conf = paths::tmux_conf();
    let st = write_if_changed(&conf, tui::TMUX_CONF, dry)?;
    say(
        dry,
        format!(
            "tmux config {}: {}",
            conf.display(),
            if dry && st != "unchanged" { format!("would be {st}") } else { st.into() }
        ),
    );

    let plist_path = paths::launch_agent_plist();
    let st = write_if_changed(&plist_path, &plist(&exe), dry)?;
    if !dry {
        std::fs::create_dir_all(paths::log_dir())?;
    }
    say(
        dry,
        format!(
            "launchd agent {}: {}",
            plist_path.display(),
            if dry && st != "unchanged" { format!("would be {st}") } else { st.into() }
        ),
    );
    acp_step(dry);
    let loaded = daemon::loaded();
    let target = daemon::target();
    let plist_arg = plist_path.to_string_lossy().into_owned();
    let mut agent = |steps: &[&[&str]]| {
        for s in steps {
            if dry {
                say(dry, format!("  launchctl {}", s.join(" ")));
            } else if let Err(e) = daemon::launchctl(s) {
                failed = Some(e);
                return;
            } else {
                println!("  launchctl {}", s.join(" "));
            }
        }
    };
    match (loaded, st) {
        (true, "unchanged") => {
            // ADHD_PORT moves the daemon the check asks (tests)
            let port = std::env::var("ADHD_PORT").ok().and_then(|p| p.parse().ok()).unwrap_or(daemon::DEFAULT_PORT);
            match daemon::running_build(port).filter(|b| *b != crate::util::build_id()) {
                Some(old) => {
                    say(dry, format!("launchd agent {LABEL}: the daemon runs another build ({old}), restarting it"));
                    agent(&[&["kickstart", "-k", &target]]);
                }
                None => say(dry, format!("launchd agent {LABEL}: already loaded, daemon is up to date")),
            }
        }
        (true, _) => {
            agent(&[&["bootout", &target], &["bootstrap", &daemon::domain(), &plist_arg], &["kickstart", &target]])
        }
        (false, _) => agent(&[&["bootstrap", &daemon::domain(), &plist_arg], &["kickstart", &target]]),
    }

    settings_step(dry, |t| install_hooks(t, &exe))?;
    match failed {
        Some(e) => Err(e.context("the launchd agent could not be loaded (everything else is done)")),
        None => Ok(()),
    }
}

pub fn uninstall(dry: bool) -> Result<()> {
    let target = daemon::target();
    if daemon::loaded() {
        if !dry {
            daemon::launchctl(&["bootout", &target])?;
        }
        say(dry, format!("launchd agent {LABEL}: booted out (launchctl bootout {target})"));
    } else {
        say(dry, format!("launchd agent {LABEL}: not loaded"));
    }
    let plist_path = paths::launch_agent_plist();
    if plist_path.exists() {
        if !dry {
            std::fs::remove_file(&plist_path)?;
        }
        say(dry, format!("launchd agent {}: deleted", plist_path.display()));
    } else {
        say(dry, format!("launchd agent {}: not present", plist_path.display()));
    }
    if paths::claude_settings().exists() {
        settings_step(dry, remove_hooks)?;
    } else {
        say(dry, format!("Claude settings {}: not present", paths::claude_settings().display()));
    }
    println!("kept: {} and {}", paths::config_dir().display(), paths::data_dir().display());
    Ok(())
}

/// `install` / `uninstall` with `--dry-run`; `install --force` also migrates while old tmux windows are open.
pub fn command(mut args: Vec<String>) -> Result<()> {
    let sub = args.remove(0);
    let dry = switch(&mut args, "dry-run");
    let force = sub == "install" && switch(&mut args, "force");
    if let Some(a) = args.first() {
        bail!("unexpected argument {a}");
    }
    if sub == "install" {
        install(dry, force)
    } else {
        uninstall(dry)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const EXE: &str = "/bin/adhd";

    fn script(dir: &Path, name: &str, body: &str) -> String {
        let p = dir.join(name);
        std::fs::write(&p, format!("#!/bin/sh\n{body}\n")).unwrap();
        std::fs::set_permissions(&p, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
        p.to_string_lossy().into_owned()
    }

    #[test]
    fn daemon_path_adds_tool_dirs_and_local_bin_once() {
        let d = crate::db::tempdir::Dir::new();
        let (a, b) = (d.path().join("a"), d.path().join("b"));
        for (dir, tool) in [(&a, "claude"), (&a, "git"), (&b, "wishlang")] {
            std::fs::create_dir_all(dir).unwrap();
            script(dir, tool, "true");
        }
        let p = daemon_path(Path::new("/h"), &format!("{}:{}:/usr/bin", a.display(), b.display()));
        assert_eq!(
            p,
            format!("/h/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:{}:{}:/h/.local/bin", a.display(), b.display())
        );
    }

    #[test]
    fn the_agent_is_resolved_through_the_login_shell_to_an_absolute_path() {
        let d = crate::db::tempdir::Dir::new();
        let agent = script(d.path(), "claude-agent-acp", "true");
        let shell = script(d.path(), "shell", &format!("echo 'last login: today'\necho {agent}"));
        assert_eq!(resolve_acp_bin(&shell).as_deref(), Some(agent.as_str()));
        // an alias, a missing file, no output and no shell at all are all "not found"
        assert_eq!(resolve_acp_bin(&script(d.path(), "alias-shell", "echo \"alias claude-agent-acp='x'\"")), None);
        assert_eq!(resolve_acp_bin(&script(d.path(), "gone-shell", "echo /no/such/claude-agent-acp")), None);
        assert_eq!(resolve_acp_bin(&script(d.path(), "silent-shell", "exit 1")), None);
        assert_eq!(resolve_acp_bin("/no/such/shell"), None);
    }

    fn events(v: &str, ev: &str) -> Vec<String> {
        let v: Value = serde_json::from_str(v).unwrap();
        v["hooks"][ev]
            .as_array()
            .unwrap()
            .iter()
            .flat_map(|g| g["hooks"].as_array().unwrap().iter().map(|h| h["command"].as_str().unwrap().to_string()))
            .collect()
    }

    const SETTINGS: &str = r#"{
    "model": "opus",
    "hooks": {
        "Stop": [
            {"hooks": [{"type": "command", "command": "other.py Stop"}]},
            {"hooks": [{"type": "command", "command": "node /x/ticket-cockpit-proto/tk.mjs hook", "timeout": 5}]}
        ],
        "PostToolUseFailure": [{"hooks": [{"type": "command", "command": "f.py"}]}]
    },
    "theme": "dark"
}
"#;

    #[test]
    fn legacy_cockpit_hooks_are_replaced_without_duplicates() {
        let old = r#"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "/h/.cargo/bin/cockpit hook"}]}]}}"#;
        let (out, lines) = install_hooks(old, EXE).unwrap();
        assert_eq!(events(&out, "Stop"), ["/bin/adhd hook"]);
        assert!(lines.contains(&"hooks.Stop: replaced 1 legacy cockpit hook(s)".to_string()));
        let (again, _) = install_hooks(&out, EXE).unwrap();
        assert_eq!(again, out);
    }

    #[test]
    fn proto_hook_is_replaced_in_place_and_the_rest_is_kept() {
        let (out, lines) = install_hooks(SETTINGS, EXE).unwrap();
        assert_eq!(events(&out, "Stop"), ["other.py Stop", "/bin/adhd hook"]);
        assert!(lines.contains(&"hooks.Stop: replaced 1 prototype tk.mjs hook(s)".to_string()));
        assert!(lines.contains(&"hooks.PostToolUse: added".to_string()));
        let v: Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v.as_object().unwrap().keys().collect::<Vec<_>>(), ["model", "hooks", "theme"]);
        assert_eq!(v["hooks"].as_object().unwrap().keys().collect::<Vec<_>>()[..2], ["Stop", "PostToolUseFailure"]);
        assert!(out.starts_with("{\n    \"model\""), "indent of the original is kept");
        assert!(out.ends_with("}\n"));
    }

    #[test]
    fn unicode_escapes_of_the_original_are_kept() {
        let text = "{\n  \"a\": \"x \\u2014 y \\ud83d\\ude00\"\n}\n";
        let (out, _) = install_hooks(text, EXE).unwrap();
        assert!(out.starts_with(&text[..text.len() - 3]), "{out}");
        let (raw, _) = install_hooks("{\"a\": \"\u{2014}\"}", EXE).unwrap();
        assert!(raw.contains('\u{2014}'));
    }

    #[test]
    fn install_twice_changes_nothing() {
        let (once, _) = install_hooks(SETTINGS, EXE).unwrap();
        let (twice, lines) = install_hooks(&once, EXE).unwrap();
        assert_eq!(once, twice);
        assert!(lines.iter().all(|l| l.ends_with("unchanged")), "{lines:?}");
    }

    #[test]
    fn a_moved_binary_updates_the_command_without_duplicates() {
        let (once, _) = install_hooks(SETTINGS, EXE).unwrap();
        let (moved, _) = install_hooks(&once, "/other/adhd").unwrap();
        assert_eq!(events(&moved, "Stop"), ["other.py Stop", "/other/adhd hook"]);
        let dup = once.replace("other.py Stop", "/bin/adhd hook");
        let (fixed, _) = install_hooks(&dup, EXE).unwrap();
        assert_eq!(events(&fixed, "Stop"), ["/bin/adhd hook"]);
    }

    #[test]
    fn uninstall_removes_only_adhd_hooks() {
        let (once, _) = install_hooks(SETTINGS, EXE).unwrap();
        let (out, lines) = remove_hooks(&once).unwrap();
        assert_eq!(events(&out, "Stop"), ["other.py Stop"]);
        assert!(!out.contains("PostToolUse\""), "events that held only ADHDev hook disappear");
        assert!(out.contains("PostToolUseFailure") && out.contains("\"theme\": \"dark\""));
        assert_eq!(lines.len(), 7);
        assert_eq!(remove_hooks(&out).unwrap().1.len(), 0);
    }

    #[test]
    fn missing_or_broken_settings() {
        let (out, _) = install_hooks("", EXE).unwrap();
        assert_eq!(events(&out, "SessionEnd"), ["/bin/adhd hook"]);
        assert!(install_hooks("{not json", EXE).is_err());
        assert!(install_hooks("[]", EXE).is_err());
    }

    #[test]
    fn paths_with_spaces_are_quoted_and_still_recognised() {
        let (out, _) = install_hooks("{}", "/a b/adhd").unwrap();
        assert_eq!(events(&out, "Stop"), ["'/a b/adhd' hook"]);
        assert!(is_adhd("'/a b/adhd' hook"));
        assert!(plist("/a&b/adhd").contains("/a&amp;b/adhd"));
    }
}
