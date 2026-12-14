//! `adhd install` / `uninstall` end to end on a temp HOME with a fake `launchctl` on PATH.
use std::path::{Path, PathBuf};
use std::process::Command;

struct Env {
    home: PathBuf,
    bin: PathBuf,
}

impl Env {
    fn new(tag: &str) -> Env {
        let root = std::env::temp_dir().join(format!("adhd-install-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let (home, bin) = (root.join("home"), root.join("bin"));
        std::fs::create_dir_all(home.join(".claude")).unwrap();
        std::fs::create_dir_all(&bin).unwrap();
        // `print` succeeds once a bootstrap happened and until a bootout
        let script = format!(
            "#!/bin/sh\necho \"$@\" >> {0}/launchctl.log\ncase \"$1\" in\n  bootstrap) touch {0}/loaded;;\n  bootout) rm -f {0}/loaded;;\n  print) test -f {0}/loaded;;\nesac\n",
            root.display()
        );
        let none = bin.join("shell-none");
        std::fs::write(&none, "#!/bin/sh\nexit 0\n").unwrap();
        std::fs::set_permissions(&none, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
        // a tmux that has windows on the old socket while `<root>/tmux-live` exists, and no server otherwise
        let tmux = bin.join("tmux");
        std::fs::write(
            &tmux,
            format!("#!/bin/sh\ntest -f {}/tmux-live && echo '1: claude* (1 panes)'\n", root.display()),
        )
        .unwrap();
        std::fs::set_permissions(&tmux, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
        let p = bin.join("launchctl");
        std::fs::write(&p, script).unwrap();
        std::fs::set_permissions(&p, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
        Env { home, bin }
    }

    fn run(&self, args: &[&str]) -> (bool, String) {
        self.run_on(args, "1")
    }

    /// `ADHD_PORT` is the daemon the install asks about its build; port 1 has none.
    fn run_on(&self, args: &[&str], port: &str) -> (bool, String) {
        self.run_shell(args, port, &self.bin.join("shell-none"))
    }

    /// `shell` is the login shell `install` asks where claude-agent-acp is.
    fn run_shell(&self, args: &[&str], port: &str, shell: &Path) -> (bool, String) {
        let out = Command::new(env!("CARGO_BIN_EXE_adhd"))
            .args(args)
            .env("SHELL", shell)
            .env("ADHD_PORT", port)
            .env("HOME", &self.home)
            .env("PATH", format!("{}:/usr/bin:/bin", self.bin.display()))
            .env_remove("ADHD_DB")
            .env_remove("CARGO_HOME")
            .output()
            .unwrap();
        (
            out.status.success(),
            format!("{}{}", String::from_utf8_lossy(&out.stdout), String::from_utf8_lossy(&out.stderr)),
        )
    }

    fn launchctl_log(&self) -> String {
        std::fs::read_to_string(self.bin.parent().unwrap().join("launchctl.log")).unwrap_or_default()
    }

    fn settings(&self) -> PathBuf {
        self.home.join(".claude/settings.json")
    }
}

impl Drop for Env {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(self.bin.parent().unwrap());
    }
}

const SETTINGS: &str = "{\n  \"theme\": \"dark\",\n  \"hooks\": {\n    \"Stop\": [\n      {\"hooks\": [{\"type\": \"command\", \"command\": \"keep.sh\"}]},\n      {\"hooks\": [{\"type\": \"command\", \"command\": \"node /p/ticket-cockpit-proto/tk.mjs hook\", \"timeout\": 5}]}\n    ]\n  }\n}\n";

fn backups(dir: &Path) -> usize {
    std::fs::read_dir(dir)
        .unwrap()
        .filter(|e| e.as_ref().unwrap().file_name().to_string_lossy().contains("adhd-backup"))
        .count()
}

#[test]
fn install_is_idempotent_and_uninstall_reverses_it() {
    let e = Env::new("full");
    std::fs::write(e.settings(), SETTINGS).unwrap();
    let exe = env!("CARGO_BIN_EXE_adhd");

    let (ok, out) = e.run(&["install"]);
    assert!(ok, "{out}");
    assert!(out.contains("tmux config") && out.contains("created"), "{out}");
    let conf = e.home.join(".config/adhdev/adhdev.tmux.conf");
    assert!(std::fs::read_to_string(conf).unwrap().contains("status off"));
    let plist = std::fs::read_to_string(e.home.join("Library/LaunchAgents/io.adhdev.daemon.plist")).unwrap();
    assert!(plist.contains(&format!("<string>{exe}</string>")) && plist.contains("<key>KeepAlive</key>"));
    assert!(plist.contains(&format!("{}/Library/Application Support/adhdev/logs/daemon.log", e.home.display())));
    // the fake launchctl/tmux dir is on the installing PATH and holds tmux, so it reaches the daemon's PATH
    assert!(plist.contains(&format!("{}/.local/bin", e.home.display())) && plist.contains(&e.bin.display().to_string()), "{plist}");
    assert!(e.launchctl_log().contains("bootstrap gui/") && e.launchctl_log().contains("kickstart gui/"));
    let s = std::fs::read_to_string(e.settings()).unwrap();
    assert!(!s.contains("tk.mjs") && s.contains("keep.sh") && s.contains("\"theme\": \"dark\""));
    assert_eq!(s.matches(&format!("{exe} hook")).count(), 7);
    assert_eq!(backups(e.settings().parent().unwrap()), 1);

    // second run: nothing changes, no new backup, no new launchctl mutation
    let log = e.launchctl_log();
    let (ok, out) = e.run(&["install"]);
    assert!(ok, "{out}");
    assert_eq!(std::fs::read_to_string(e.settings()).unwrap(), s);
    assert_eq!(backups(e.settings().parent().unwrap()), 1);
    assert!(out.contains("already loaded") && out.contains("Claude settings") && out.contains("unchanged"), "{out}");
    assert_eq!(e.launchctl_log().matches("bootstrap").count(), log.matches("bootstrap").count());

    let (ok, out) = e.run(&["uninstall"]);
    assert!(ok, "{out}");
    assert!(e.launchctl_log().contains("bootout gui/"));
    assert!(!e.home.join("Library/LaunchAgents/io.adhdev.daemon.plist").exists());
    let s = std::fs::read_to_string(e.settings()).unwrap();
    assert!(!s.contains("adhd hook") && s.contains("keep.sh"));
    assert!(e.home.join(".config/adhdev/adhdev.tmux.conf").exists(), "config is kept");
}

#[test]
fn install_stores_the_agent_found_by_the_login_shell_for_the_daemon() {
    let e = Env::new("acp");
    let agent = e.bin.join("claude-agent-acp");
    std::fs::write(&agent, "#!/bin/sh\n").unwrap();
    std::fs::set_permissions(&agent, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    let shell = e.bin.join("login-shell");
    std::fs::write(&shell, format!("#!/bin/sh\necho {}\n", agent.display())).unwrap();
    std::fs::set_permissions(&shell, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    let (ok, out) = e.run(&["install"]);
    assert!(ok && out.contains("claude-agent-acp: not found"), "{out}");
    let setting = || {
        let out = Command::new(env!("CARGO_BIN_EXE_adhd"))
            .args(["tool", "settings.get"])
            .env("HOME", &e.home)
            .env_remove("ADHD_DB")
            .output()
            .unwrap();
        let all: serde_json::Value = serde_json::from_slice(&out.stdout).unwrap();
        all.as_array().unwrap().iter().find(|s| s["key"] == "acp_bin").unwrap()["value"].clone()
    };
    assert_eq!(setting(), "");
    let (ok, out) = e.run_shell(&["install", "--dry-run"], "1", &shell);
    assert!(ok && out.contains("would be stored as acp_bin"), "{out}");
    assert_eq!(setting(), "", "a dry run stores nothing");
    let (ok, out) = e.run_shell(&["install"], "1", &shell);
    assert!(ok && out.contains("(stored as acp_bin)"), "{out}");
    assert_eq!(setting(), agent.to_string_lossy().as_ref());
}

#[test]
fn dry_run_writes_nothing_and_never_mutates_launchd() {
    let e = Env::new("dry");
    std::fs::write(e.settings(), SETTINGS).unwrap();
    let (ok, out) = e.run(&["install", "--dry-run"]);
    assert!(ok, "{out}");
    assert!(out.contains("(dry-run) tmux config") && out.contains("would be created"), "{out}");
    assert!(out.contains("hooks.Stop: replaced 1 prototype") && out.contains("launchctl bootstrap"), "{out}");
    assert_eq!(std::fs::read_to_string(e.settings()).unwrap(), SETTINGS);
    assert!(!e.home.join(".config").exists() && !e.home.join("Library").exists());
    assert!(!e.launchctl_log().contains("bootstrap"));
    assert_eq!(backups(e.settings().parent().unwrap()), 0);
    let (ok, out) = e.run(&["uninstall", "--dry-run"]);
    assert!(ok, "{out}");
}

#[test]
fn unusable_settings_are_left_alone() {
    let e = Env::new("bad");
    std::fs::write(e.settings(), "{ nope").unwrap();
    let (ok, out) = e.run(&["install"]);
    assert!(!ok && out.contains("left untouched"), "{out}");
    assert_eq!(std::fs::read_to_string(e.settings()).unwrap(), "{ nope");
}

struct Daemon(std::process::Child);

impl Drop for Daemon {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

#[test]
fn install_restarts_a_daemon_of_another_build() {
    let e = Env::new("build");
    std::fs::write(e.settings(), SETTINGS).unwrap();
    let (ok, out) = e.run(&["install"]);
    assert!(ok, "{out}");

    // a daemon that claims to be an older build, on a free private port
    let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port().to_string();
    let _d = Daemon(
        Command::new(env!("CARGO_BIN_EXE_adhd"))
            .args(["daemon", "run", "--port", &port])
            .env("HOME", &e.home)
            .env("ADHD_DB", e.home.join("adhdev.db"))
            .env("ADHD_TMUX_SOCKET", format!("adhd-test-install-{port}"))
            .env("ADHD_BUILD", "old-build")
            .stdout(std::process::Stdio::null())
            .spawn()
            .unwrap(),
    );
    let status = || {
        Command::new(env!("CARGO_BIN_EXE_adhd"))
            .args(["daemon", "status", "--port", &port])
            .env("HOME", &e.home)
            .output()
            .unwrap()
    };
    let mut up = false;
    for _ in 0..100 {
        up = status().status.success();
        if up {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    assert!(up, "the test daemon answers");
    let out = String::from_utf8_lossy(&status().stdout).into_owned();
    assert!(out.contains("build    old-build"), "{out}");

    let kicks = |e: &Env| e.launchctl_log().matches("kickstart -k").count();
    let (ok, out) = e.run_on(&["install"], &port);
    assert!(ok, "{out}");
    assert!(out.contains("runs another build (old-build), restarting it"), "{out}");
    assert_eq!(kicks(&e), 1, "{}", e.launchctl_log());

    // nothing running on the asked port: nothing to restart
    let (ok, out) = e.run(&["install"]);
    assert!(ok && out.contains("up to date") && kicks(&e) == 1, "{out}");
}

/// An install of the former name: data, config, launchd agent, hooks and a `cargo install`ed binary.
fn seed_legacy(e: &Env) {
    let h = &e.home;
    let data = h.join("Library/Application Support/cockpit");
    std::fs::create_dir_all(&data).unwrap();
    std::fs::write(data.join("cockpit.db"), "db").unwrap();
    std::fs::write(data.join("cockpit.db-wal"), "wal").unwrap();
    std::fs::create_dir_all(h.join(".config/cockpit")).unwrap();
    std::fs::write(h.join(".config/cockpit/cockpit.tmux.conf"), "old conf").unwrap();
    std::fs::create_dir_all(h.join("Library/LaunchAgents")).unwrap();
    std::fs::write(h.join("Library/LaunchAgents/io.cockpit.daemon.plist"), "old plist").unwrap();
    std::fs::create_dir_all(h.join(".cargo/bin")).unwrap();
    std::fs::write(h.join(".cargo/bin/cockpit"), "old binary").unwrap();
    let hook = |c: &str| format!("{{\"hooks\": [{{\"type\": \"command\", \"command\": \"{c}\", \"timeout\": 5}}]}}");
    let events: Vec<String> = ["Stop", "SessionStart"]
        .iter()
        .map(|ev| format!("\"{ev}\": [{}, {}]", hook("keep.sh"), hook("/Users/x/.cargo/bin/cockpit hook")))
        .collect();
    std::fs::write(e.settings(), format!("{{\"hooks\": {{{}}}}}", events.join(","))).unwrap();
}

#[test]
fn install_migrates_a_cockpit_install_and_a_second_run_changes_nothing() {
    let e = Env::new("legacy");
    seed_legacy(&e);
    let exe = env!("CARGO_BIN_EXE_adhd");
    let (ok, out) = e.run(&["install"]);
    assert!(ok, "{out}");
    let h = &e.home;
    assert!(e.launchctl_log().contains("bootout gui/") && e.launchctl_log().contains("io.cockpit.daemon"));
    assert!(!h.join("Library/LaunchAgents/io.cockpit.daemon.plist").exists());
    assert!(h.join("Library/LaunchAgents/io.adhdev.daemon.plist").exists());
    let data = h.join("Library/Application Support/adhdev");
    assert!(!h.join("Library/Application Support/cockpit").exists());
    assert_eq!(std::fs::read_to_string(data.join("adhdev.db")).unwrap(), "db");
    assert_eq!(std::fs::read_to_string(data.join("adhdev.db-wal")).unwrap(), "wal");
    assert!(!data.join("cockpit.db").exists());
    assert!(!h.join(".config/cockpit").exists());
    assert!(h.join(".config/adhdev/adhdev.tmux.conf").exists());
    let s = std::fs::read_to_string(e.settings()).unwrap();
    assert!(!s.contains("cockpit hook") && s.contains("keep.sh"), "{s}");
    assert_eq!(s.matches(&format!("{exe} hook")).count(), 7);
    let link = h.join(".cargo/bin/cockpit");
    assert_eq!(std::fs::canonicalize(&link).unwrap(), std::fs::canonicalize(exe).unwrap());
    assert!(link.symlink_metadata().unwrap().file_type().is_symlink());

    // second run: nothing left to migrate
    let (before, log) = (s, e.launchctl_log());
    let (ok, out) = e.run(&["install"]);
    assert!(ok && !out.contains("legacy /") && !out.contains("legacy launchd"), "{out}");
    assert_eq!(std::fs::read_to_string(e.settings()).unwrap(), before);
    assert_eq!(e.launchctl_log().matches("bootout").count(), log.matches("bootout").count());
    assert_eq!(std::fs::read_to_string(data.join("adhdev.db")).unwrap(), "db");
}

#[test]
fn install_refuses_while_old_tmux_windows_are_open_unless_forced() {
    let e = Env::new("legacy-tmux");
    seed_legacy(&e);
    std::fs::write(e.home.parent().unwrap().join("tmux-live"), "").unwrap();
    let (ok, out) = e.run(&["install"]);
    assert!(!ok && out.contains("--force") && out.contains("tmux -L cockpit"), "{out}");
    assert!(e.home.join("Library/Application Support/cockpit/cockpit.db").exists(), "nothing was touched");
    assert!(e.home.join("Library/LaunchAgents/io.cockpit.daemon.plist").exists());
    assert!(!e.launchctl_log().contains("boot"));

    let (ok, out) = e.run(&["install", "--force"]);
    assert!(ok, "{out}");
    assert!(e.home.join("Library/Application Support/adhdev/adhdev.db").exists());
    assert!(!e.home.join("Library/Application Support/cockpit").exists());
}

#[test]
fn install_dry_run_reports_the_migration_and_writes_nothing() {
    let e = Env::new("legacy-dry");
    seed_legacy(&e);
    let settings = std::fs::read_to_string(e.settings()).unwrap();
    let (ok, out) = e.run(&["install", "--dry-run"]);
    assert!(ok, "{out}");
    assert!(out.contains("(dry-run) legacy") && out.contains("io.cockpit.daemon") && out.contains("symlink"), "{out}");
    let h = &e.home;
    assert!(h.join("Library/Application Support/cockpit/cockpit.db").exists());
    assert!(!h.join("Library/Application Support/adhdev").exists());
    assert!(h.join(".config/cockpit/cockpit.tmux.conf").exists() && !h.join(".config/adhdev").exists());
    assert!(h.join("Library/LaunchAgents/io.cockpit.daemon.plist").exists());
    assert!(!h.join("Library/LaunchAgents/io.adhdev.daemon.plist").exists());
    assert!(!h.join(".cargo/bin/cockpit").symlink_metadata().unwrap().file_type().is_symlink());
    assert_eq!(std::fs::read_to_string(e.settings()).unwrap(), settings);
    assert!(!e.launchctl_log().contains("boot"), "dry-run changes nothing: {}", e.launchctl_log());
}
