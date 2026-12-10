use super::fake::{chunk, Fake};
use super::*;
use crate::db::tempdir::Dir;
use crate::http::tests::{req, send};
use crate::http::{router, AppState};
use crate::tickets::NewTicket;
use crate::tmux::Tmux;
use axum::http::StatusCode;
use std::time::Duration;

struct H {
    _d: Dir,
    ctx: Ctx,
    fake: Fake,
    hub: Arc<Hub>,
}

fn harness() -> H {
    let d = Dir::new();
    let ctx = Ctx::for_test(d.path(), Tmux::private("acp"));
    let fake = Fake::default();
    let hub = Hub::new(ctx.clone(), fake.spawn());
    H { _d: d, ctx, fake, hub }
}

fn ticket(h: &H, title: &str, body: &str) -> String {
    let conn = h.ctx.db().unwrap();
    tickets::create(
        &conn,
        NewTicket { repo: "demo".into(), title: title.into(), body: body.into(), ..Default::default() },
    )
    .unwrap()
}

async fn until(what: &str, f: impl Fn() -> bool) {
    for _ in 0..300 {
        if f() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    panic!("timed out waiting for {what}");
}

/// The seed turn is sent in the background: wait until the agent holds the n-th prompt.
async fn until_prompts(fake: &Fake, n: usize) {
    until(&format!("{n} prompts"), || fake.params("session/prompt").len() >= n).await;
}

fn state(h: &H, key: &str) -> String {
    h.hub.view(key).unwrap()["state"].as_str().unwrap().to_string()
}

async fn until_state(h: &H, key: &str, want: &str) {
    until(&format!("{key} to be {want}"), || state(h, key) == want).await;
}

fn is<E: std::error::Error + Send + Sync + 'static>(e: &anyhow::Error) -> bool {
    e.downcast_ref::<E>().is_some()
}

fn signals(h: &H) -> Vec<String> {
    let c = h.ctx.db().unwrap();
    crate::db::rows(&c, "SELECT kind, boss, value FROM round_signals ORDER BY rowid", [])
        .unwrap()
        .iter()
        .map(|s| format!("{}:{}", s["kind"].as_str().unwrap(), s["boss"].as_str().unwrap_or("")))
        .collect()
}

fn start_round(h: &H, lineup: &[&str]) {
    tools::call(&h.ctx, "round.start", json!({"planned_min": 25, "lineup": lineup})).unwrap();
}

use crate::tools;

#[tokio::test]
async fn start_runs_the_handshake_with_the_ticket_in_the_system_prompt_and_works_on_it_at_once() {
    let h = harness();
    let k = ticket(&h, "fix the parser", "- [ ] lexer\n- [x] tokens");
    h.fake.configure(|c| c.hold = true);
    let v = h.hub.start(&k, StartArgs::default()).await.unwrap();
    assert_eq!((v["state"].as_str(), v["key"].as_str()), (Some("working"), Some("DEM-1")));
    assert_eq!(h.fake.params("initialize")[0]["protocolVersion"], 1);
    let new = &h.fake.params("session/new")[0];
    let sys = &new["systemPrompt"];
    assert_eq!(sys["mode"], "append");
    let text = sys["content"][0]["text"].as_str().unwrap();
    assert!(
        text.contains("DEM-1: fix the parser") && text.contains("- [ ] lexer") && text.contains("[[ask]]"),
        "{text}"
    );
    assert_eq!(new["mcpServers"], json!([]));
    until_prompts(&h.fake, 1).await;
    let p = &h.fake.params("session/prompt")[0];
    assert_eq!(p["sessionId"], "fake-1");
    assert!(p["prompt"][0]["text"].as_str().unwrap().starts_with("Ticket DEM-1: fix the parser"));
    // the row exists, so a tmux start sees it
    assert!(is_live(&h.ctx.db().unwrap(), &k));
    let ev = tickets::events(&h.ctx.db().unwrap(), &k).unwrap();
    assert_eq!(ev.last().unwrap()["kind"], "dispatched");
    // starting again is idempotent
    h.hub.start(&k, StartArgs::default()).await.unwrap();
    assert_eq!(h.fake.spawns(), 1);
}

#[tokio::test]
async fn the_system_prompt_carries_the_workflow_only_for_a_ticket_in_a_project() {
    let h = harness();
    let conn = h.ctx.db().unwrap();
    let plain =
        tickets::create(&conn, NewTicket { repo: "other".into(), title: "x".into(), ..Default::default() }).unwrap();
    let k = ticket(&h, "in a project", "");
    tickets::update(&conn, &k, json!({"project": "P"}).as_object().unwrap(), None).unwrap();
    crate::projects::set_ship(&conn, "P", Some("pr"), None).unwrap();
    for key in [&plain, &k] {
        h.hub.start(key, StartArgs::default()).await.unwrap();
    }
    let prompts: Vec<String> = h
        .fake
        .params("session/new")
        .iter()
        .map(|n| n["systemPrompt"]["content"][0]["text"].as_str().unwrap().to_string())
        .collect();
    assert!(!prompts[0].contains("How work is done here"), "a repo that belongs to no project");
    let w = &prompts[1];
    assert!(
        w.contains(&format!("tracked as ticket {k}")) && w.contains("gh pr create") && w.contains("[[ask]]"),
        "{w}"
    );
    assert!(!w.contains("--session"), "the app's sessions have no hook session id");
}

#[tokio::test]
async fn a_turn_streams_into_the_view_and_ends_in_your_turn() {
    let h = harness();
    let k = ticket(&h, "t", "");
    h.fake.configure(|c| {
        c.hold = true;
        c.updates = vec![chunk("[[status]] running tests\n[[say]] he")];
    });
    h.hub.start(&k, StartArgs::default()).await.unwrap();
    until("the first chunk", || h.hub.view(&k).unwrap()["status"] == "running tests").await;
    let v = h.hub.view(&k).unwrap();
    assert_eq!((v["state"].as_str(), v["segments"][1]["text"].as_str()), (Some("working"), Some("he")));
    h.fake.update(chunk("llo"));
    until("hello", || h.hub.view(&k).unwrap()["segments"][1]["text"] == "hello").await;
    h.fake.release();
    until_state(&h, &k, "turn").await;
    let v = h.hub.view(&k).unwrap();
    assert_eq!(v["stop_reason"], "end_turn");
    assert!(v["log"].as_array().unwrap().iter().any(|l| l["role"] == "say" && l["text"] == "hello"));
}

#[tokio::test]
async fn a_second_prompt_while_a_turn_runs_is_a_conflict() {
    let h = harness();
    let k = ticket(&h, "t", "");
    h.fake.configure(|c| c.hold = true);
    h.hub.start(&k, StartArgs::default()).await.unwrap();
    until_prompts(&h.fake, 1).await;
    let e = h.hub.prompt(&k, "again").await.unwrap_err();
    assert!(is::<Conflict>(&e), "{e:#}");
    assert_eq!(h.fake.params("session/prompt").len(), 1, "the second prompt never reached the agent");
    h.fake.release();
    until_state(&h, &k, "turn").await;
    h.hub.prompt(&k, "now it works").await.unwrap();
    assert!(h.hub.prompt(&k, "  ").await.is_err(), "an empty prompt is refused");
}

#[tokio::test]
async fn a_permission_request_reaches_the_view_and_the_answer_reaches_the_agent() {
    let h = harness();
    let k = ticket(&h, "t", "");
    h.fake.configure(|c| c.permission = true);
    h.hub.start(&k, StartArgs::default()).await.unwrap();
    until_state(&h, &k, "needs").await;
    let p = h.hub.view(&k).unwrap()["permission"].clone();
    assert_eq!((p["title"].as_str(), p["options"][1]["optionId"].as_str()), (Some("Run the tests"), Some("reject")));
    assert!(h.hub.permission(&k, "nope").await.is_err());
    let v = h.hub.permission(&k, "allow").await.unwrap();
    assert_eq!(v["state"], "working");
    until_state(&h, &k, "turn").await;
    let answer = h.fake.received().into_iter().find(|m| m["id"] == "perm-1" && m.get("method").is_none()).unwrap();
    assert_eq!(answer["result"]["outcome"], json!({"outcome": "selected", "optionId": "allow"}));
    assert!(is::<Conflict>(&h.hub.permission(&k, "allow").await.unwrap_err()), "nothing is pending any more");
}

#[tokio::test]
async fn cancel_interrupts_the_turn_and_refuses_a_pending_permission() {
    let h = harness();
    let k = ticket(&h, "t", "");
    h.fake.configure(|c| c.hold = true);
    h.hub.start(&k, StartArgs::default()).await.unwrap();
    until_prompts(&h.fake, 1).await;
    h.hub.cancel(&k).await.unwrap();
    until_state(&h, &k, "turn").await;
    assert_eq!(h.hub.view(&k).unwrap()["stop_reason"], "cancelled");
    assert_eq!(h.fake.params("session/cancel").len(), 1);
    // while it asks
    h.fake.configure(|c| {
        c.hold = false;
        c.permission = true;
    });
    h.hub.prompt(&k, "run it").await.unwrap();
    until_state(&h, &k, "needs").await;
    h.hub.cancel(&k).await.unwrap();
    until_state(&h, &k, "turn").await;
    let answer =
        h.fake.received().into_iter().rev().find(|m| m["id"] == "perm-1" && m.get("method").is_none()).unwrap();
    assert_eq!(answer["result"]["outcome"]["outcome"], "cancelled");
    assert!(is::<NotFound>(&h.hub.cancel("DEM-9").await.unwrap_err()));
}

#[tokio::test]
async fn the_agent_exiting_ends_the_session_with_an_error_and_fails_the_turn() {
    let h = harness();
    let k = ticket(&h, "t", "");
    h.fake.configure(|c| c.hold = true);
    h.hub.start(&k, StartArgs::default()).await.unwrap();
    h.fake.crash();
    until_state(&h, &k, "ended").await;
    let v = h.hub.view(&k).unwrap();
    assert_eq!(v["error"], "agent exited");
    assert!(v["log"].as_array().unwrap().iter().any(|l| l["role"] == "error"), "the failed turn is logged");
    assert!(!is_live(&h.ctx.db().unwrap(), &k), "the database no longer calls it live");
    // a prompt brings it back
    h.fake.configure(|c| c.hold = false);
    h.hub.prompt(&k, "back").await.unwrap();
    assert_eq!(h.fake.spawns(), 2);
    until_state(&h, &k, "turn").await;
}

#[tokio::test]
async fn an_agent_that_dies_during_the_turn_ends_it_as_ended_not_as_your_turn() {
    let h = harness();
    let k = ticket(&h, "t", "");
    h.fake.configure(|c| c.crash_on_prompt = true);
    h.hub.start(&k, StartArgs::default()).await.unwrap();
    until_state(&h, &k, "ended").await;
    assert_eq!(h.hub.view(&k).unwrap()["error"], "agent exited");
}

#[tokio::test(start_paused = true)]
async fn an_initialize_that_is_never_answered_times_out_and_removes_the_session() {
    let h = harness();
    let k = ticket(&h, "t", "");
    h.fake.configure(|c| c.silent_init = true);
    let t0 = tokio::time::Instant::now();
    let e = h.hub.start(&k, StartArgs::default()).await.unwrap_err();
    assert!(format!("{e:#}").contains("did not answer initialize within 30s"), "{e:#}");
    assert!(t0.elapsed() >= Duration::from_secs(30));
    assert!(h.hub.get(&k).is_none());
    let conn = h.ctx.db().unwrap();
    assert!(!is_live(&conn, &k));
    assert_eq!(h.hub.view(&k).unwrap()["state"], "none", "no trace of the failed start");
    // the next start works
    h.fake.configure(|c| c.silent_init = false);
    h.hub.start(&k, StartArgs::default()).await.unwrap();
}

#[tokio::test]
async fn a_failed_session_new_removes_the_session_too() {
    let h = harness();
    let k = ticket(&h, "t", "");
    let spawn: Spawn = Arc::new(|_, _| {
        let (client, agent) = tokio::io::duplex(4096);
        let (cr, cw) = tokio::io::split(client);
        drop(agent); // the agent is gone before it says anything
        Ok(Transport { read: Box::new(cr), write: Box::new(cw), child: None })
    });
    let hub = Hub::new(h.ctx.clone(), spawn);
    assert!(hub.start(&k, StartArgs::default()).await.is_err());
    assert!(hub.get(&k).is_none() && !is_live(&h.ctx.db().unwrap(), &k));
    let broken: Spawn = Arc::new(|_, _| Err(anyhow!("cannot start claude-agent-acp")));
    let hub = Hub::new(h.ctx.clone(), broken);
    assert!(hub.start(&k, StartArgs::default()).await.unwrap_err().to_string().contains("cannot start"));
}

#[tokio::test]
async fn a_restart_resumes_the_stored_session_with_load_when_the_agent_can() {
    let h = harness();
    let k = ticket(&h, "t", "");
    h.fake.configure(|c| {
        c.load_session = true;
        c.replay_on_load = Some("[[say]] old words".into());
    });
    h.hub.start(&k, StartArgs::default()).await.unwrap();
    until_state(&h, &k, "turn").await;
    // the daemon restarts: a new hub over the same database, the old agent gone
    h.hub.stop(&k);
    let hub = Hub::new(h.ctx.clone(), h.fake.spawn());
    hub.recover().unwrap();
    let v = hub.view(&k).unwrap();
    assert_eq!(
        (v["state"].as_str(), v["resumable"].as_bool(), v["session"].as_str()),
        (Some("ended"), Some(true), Some("fake-1"))
    );
    assert_eq!(h.fake.spawns(), 1, "nothing runs until the user acts");
    let v = hub.prompt(&k, "carry on").await.unwrap();
    assert_eq!(h.fake.spawns(), 2);
    let load = &h.fake.params("session/load")[0];
    assert_eq!((load["sessionId"].as_str(), load["cwd"].is_string()), (Some("fake-1"), true));
    assert_eq!(load["systemPrompt"]["mode"], "append");
    assert_eq!(h.fake.params("session/new").len(), 1, "no second session/new");
    until_prompts(&h.fake, 2).await;
    assert_eq!(h.fake.params("session/prompt")[1]["sessionId"], "fake-1");
    assert!(!v["message"].as_str().unwrap().contains("old words"), "replayed history is not new output");
    until("the turn", || hub.view(&k).unwrap()["state"] == "turn").await;
    assert!(!hub.view(&k).unwrap()["log"].to_string().contains("old words"));
}

#[tokio::test]
async fn without_load_session_a_restart_starts_a_new_one_and_says_so() {
    for fail_load in [false, true] {
        let h = harness();
        let k = ticket(&h, "t", "");
        h.fake.configure(|c| {
            c.load_session = fail_load; // advertised, but the agent refuses
            c.fail_load = fail_load;
        });
        h.hub.start(&k, StartArgs::default()).await.unwrap();
        until_state(&h, &k, "turn").await;
        h.hub.stop(&k);
        let hub = Hub::new(h.ctx.clone(), h.fake.spawn());
        let v = hub.prompt(&k, "carry on").await.unwrap();
        assert_eq!(h.fake.params("session/new").len(), 2, "fail_load={fail_load}");
        assert_eq!(h.fake.params("session/load").len(), usize::from(fail_load));
        let log = v["log"].to_string();
        assert!(log.contains("previous session could not be resumed"), "{log}");
        until_prompts(&h.fake, 2).await;
        assert_eq!(h.fake.params("session/prompt")[1]["sessionId"], "fake-2");
        let stored = crate::db::rows(&h.ctx.db().unwrap(), "SELECT session_id FROM acp_sessions", []).unwrap();
        assert_eq!(stored[0]["session_id"], "fake-2");
    }
}

#[tokio::test]
async fn acting_on_a_session_that_never_existed_is_not_found() {
    let h = harness();
    let k = ticket(&h, "t", "");
    assert!(is::<NotFound>(&h.hub.prompt(&k, "hi").await.unwrap_err()));
    assert!(is::<NotFound>(&h.hub.permission(&k, "allow").await.unwrap_err()));
    assert!(is::<NotFound>(&h.hub.start("DEM-99", StartArgs::default()).await.unwrap_err()));
    assert_eq!(h.hub.view(&k).unwrap()["state"], "none");
    assert!(!h.hub.stop(&k));
}

#[tokio::test]
async fn recover_ends_what_the_database_still_calls_live() {
    let h = harness();
    let k = ticket(&h, "t", "");
    h.hub.start(&k, StartArgs::default()).await.unwrap();
    until_state(&h, &k, "turn").await;
    assert!(is_live(&h.ctx.db().unwrap(), &k));
    let hub = Hub::new(h.ctx.clone(), h.fake.spawn());
    hub.recover().unwrap();
    assert!(!is_live(&h.ctx.db().unwrap(), &k));
}

#[tokio::test]
async fn a_tmux_session_on_the_ticket_blocks_an_acp_one() {
    let h = harness();
    let k = ticket(&h, "t", "");
    let conn = h.ctx.db().unwrap();
    conn.execute("INSERT INTO sessions(id,repo,cwd,state) VALUES('hook-1','demo','/tmp','working')", []).unwrap();
    conn.execute("UPDATE tickets SET session='hook-1', status='doing' WHERE key=?", [&k]).unwrap();
    let e = h.hub.start(&k, StartArgs::default()).await.unwrap_err();
    assert!(is::<Conflict>(&e) && e.to_string().contains("hook-1"), "{e:#}");
    assert_eq!(h.fake.spawns(), 0);
    conn.execute("UPDATE sessions SET ended='2026-12-02T10:00:00.000Z', state='ended'", []).unwrap();
    h.hub.start(&k, StartArgs::default()).await.unwrap();
    // and the other way round
    let e = tools::call(&h.ctx, "ticket.start", json!({"key": k})).unwrap_err();
    assert!(is::<Conflict>(&e), "{e:#}");
}

#[tokio::test]
async fn sessions_of_closed_tickets_are_reaped_once_their_turn_is_over() {
    let h = harness();
    let k = ticket(&h, "t", "");
    h.fake.configure(|c| c.hold = true);
    h.hub.start(&k, StartArgs::default()).await.unwrap();
    until_prompts(&h.fake, 1).await;
    tools::call(&h.ctx, "ticket.close", json!({"key": k})).unwrap(); // the CLI, another process
    h.hub.reap();
    assert!(h.hub.is_live(&k), "a turn in progress is not cut off");
    h.fake.release();
    until_state(&h, &k, "turn").await;
    h.hub.reap();
    assert!(!h.hub.is_live(&k));
    assert!(!is_live(&h.ctx.db().unwrap(), &k));
    assert_eq!(h.hub.view(&k).unwrap()["state"], "ended");
}

#[tokio::test]
async fn the_quest_giver_has_its_own_key_namespace_prompt_and_no_seed_turn() {
    let h = harness();
    let conn = h.ctx.db().unwrap();
    tickets::remember_repo(&conn, "/tmp").unwrap();
    conn.execute("INSERT INTO projects(name, repo) VALUES('PSA', 'tmp')", []).unwrap();
    let v = h.hub.start("quest:PSA", StartArgs { minutes: Some(30.0), ..Default::default() }).await.unwrap();
    assert_eq!((v["state"].as_str(), v["cwd"].as_str()), (Some("turn"), Some("/tmp")));
    let text = h.fake.params("session/new")[0]["systemPrompt"]["content"][0]["text"].as_str().unwrap().to_string();
    assert!(text.contains("quest giver") && text.contains("30-minute"));
    assert!(h.fake.params("session/prompt").is_empty());
    // a message with quests folds into offers
    h.fake.configure(|c| c.updates = vec![chunk("[[quest]] DEM-1: groom it\nwhy\n- [ ] a\n- [ ] b")]);
    let v = h.hub.prompt("quest:PSA", "what next?").await.unwrap();
    assert_eq!(v["key"], "quest:PSA");
    until("the offer", || h.hub.view("quest:PSA").unwrap()["offers"][0]["key"] == "DEM-1").await;
    let o = &h.hub.view("quest:PSA").unwrap()["offers"][0];
    assert_eq!((o["type"].as_str(), o["objectives"].as_array().map(Vec::len)), (Some("quest"), Some(2)));
}

#[tokio::test]
async fn the_agent_is_started_with_the_marker_env_from_the_configured_binary() {
    let h = harness();
    let out = h._d.path().join("env.txt");
    let bin = h._d.path().join("fake-agent");
    std::fs::write(
        &bin,
        format!("#!/bin/sh\necho \"acp=$ADHD_ACP cwd=$(pwd)\" > {}\necho noise >&2\ncat > /dev/null\n", out.display()),
    )
    .unwrap();
    std::fs::set_permissions(&bin, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    let conn = h.ctx.db().unwrap();
    assert_eq!(agent_status(&conn), json!({"bin": null, "usable": false}));
    settings::set(&conn, "acp_bin", &json!(bin.to_string_lossy())).unwrap();
    assert_eq!(agent_status(&conn)["usable"], true);
    let mut t = real_spawn(h.ctx.clone())(h._d.path(), "DEM-1").unwrap();
    until("the script to run", || out.exists() && std::fs::read_to_string(&out).is_ok_and(|s| s.ends_with('\n'))).await;
    let got = std::fs::read_to_string(&out).unwrap();
    assert!(got.starts_with("acp=1 cwd="), "{got}");
    if let Some(c) = t.child.as_mut() {
        c.start_kill().unwrap();
    }
    assert!(real_spawn(h.ctx.clone())(&h._d.path().join("missing"), "DEM-1").is_err());
    settings::set(&conn, "acp_bin", &json!("/nonexistent/agent")).unwrap();
    assert_eq!(agent_status(&conn)["usable"], false);
}

#[tokio::test]
async fn the_combo_signals_follow_the_session_into_the_round() {
    let h = harness();
    let (a, b) = (ticket(&h, "one", ""), ticket(&h, "two", ""));
    let outsider = ticket(&h, "not in the lineup", "");
    start_round(&h, &[&a, &b]);
    {
        let c = h.ctx.db().unwrap();
        c.execute("INSERT INTO fights(created) VALUES('x')", []).unwrap();
        c.execute("INSERT INTO bosses(fight, ticket, agent, joined) VALUES(1,?,1,'x'),(1,?,1,'x')", [&a, &b]).unwrap();
    }
    // a boss that finishes its seed turn waits on you; its completed tool calls count
    h.fake.configure(|c| {
        c.updates = vec![
            json!({"sessionUpdate": "tool_call", "toolCallId": "t1", "title": "ls", "status": "pending"}),
            json!({"sessionUpdate": "tool_call_update", "toolCallId": "t1", "status": "completed"}),
        ]
    });
    h.hub.start(&a, StartArgs::default()).await.unwrap();
    until_state(&h, &a, "turn").await;
    until("the wait", || signals(&h).contains(&format!("wait:{a}"))).await;
    assert_eq!(
        signals(&h),
        [format!("tool:{a}"), format!("wait:{a}")],
        "a start is not a wait, a seed is not a prompt"
    );
    // the other boss works while you answer the first: juggling
    h.fake.configure(|c| {
        c.updates = vec![];
        c.hold = true;
    });
    h.hub.start(&b, StartArgs::default()).await.unwrap();
    h.hub.prompt(&a, "keep going with the tests").await.unwrap();
    let got = signals(&h);
    assert_eq!(&got[2..], [format!("prompt:{a}"), format!("juggle:{a}")], "{got:?}");
    until_prompts(&h.fake, 3).await;
    // a permission is a wait; answering it is an answer
    h.fake.release();
    until_state(&h, &b, "turn").await;
    h.fake.configure(|c| {
        c.hold = false;
        c.permission = true;
    });
    h.hub.prompt(&b, "run").await.unwrap();
    until_state(&h, &b, "needs").await;
    h.hub.permission(&b, "allow").await.unwrap();
    until_state(&h, &b, "turn").await;
    let got = signals(&h).join(" ");
    // a is still working, so b's reply juggles; the permission waits, its answer unblocks, the turn's end waits again
    assert!(got.ends_with(&format!("prompt:{b} juggle:{b} wait:{b} answer:{b} wait:{b}")), "{got}");
    // a boss leaving the lineup's round stays silent, and the agent dying while it waits ends the wait
    h.hub.stop(&b);
    assert!(signals(&h).last().unwrap().starts_with("unwait:"), "{:?}", signals(&h));
    let n = signals(&h).len();
    h.fake.configure(|c| c.permission = false);
    h.hub.start(&outsider, StartArgs::default()).await.unwrap();
    until_state(&h, &outsider, "turn").await;
    h.hub.prompt(&outsider, "hello").await.unwrap();
    assert_eq!(signals(&h).len(), n, "bosses outside the lineup send nothing");
}

#[tokio::test]
async fn prompt_text_reaches_the_round_so_repeats_and_lazy_words_can_be_scored() {
    let h = harness();
    let k = ticket(&h, "t", "");
    start_round(&h, &[&k]);
    h.hub.start(&k, StartArgs::default()).await.unwrap();
    until_state(&h, &k, "turn").await;
    h.hub.prompt(&k, "ok").await.unwrap();
    let c = h.ctx.db().unwrap();
    let rows = crate::db::rows(&c, "SELECT kind, value FROM round_signals WHERE kind='prompt'", []).unwrap();
    assert_eq!(rows[0]["value"], "ok");
}

// ---- fights

async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> T {
    tokio::task::spawn_blocking(f).await.unwrap()
}

/// The tools are synchronous and run on a blocking thread of the daemon, as here.
async fn join(h: &H, key: &str, fight: Option<i64>, agent: bool) -> Result<Value> {
    let (ctx, key) = (h.ctx.clone(), key.to_string());
    blocking(move || fights::join(&ctx, &key, fight, agent, Default::default())).await
}

async fn flee(h: &H, key: &str, status: &str) -> Result<Value> {
    let (ctx, key, status) = (h.ctx.clone(), key.to_string(), status.to_string());
    blocking(move || fights::flee(&ctx, &key, &status)).await
}

async fn defeat(h: &H, key: &str) -> Result<Value> {
    let (ctx, key) = (h.ctx.clone(), key.to_string());
    blocking(move || fights::defeat(&ctx, &key, "done it")).await
}

#[tokio::test]
async fn a_boss_carries_its_phase_and_the_sessions_log_shows_the_clears() {
    let h = harness();
    let k = ticket(&h, "t", "");
    let conn = h.ctx.db().unwrap();
    let set = |v: Value| tickets::update(&conn, &k, v.as_object().unwrap(), None).unwrap();
    set(json!({"status": "doing", "phase": "plan"}));
    h.hub.start(&k, StartArgs::default()).await.unwrap();
    set(json!({"phase": "build", "ready": true}));
    let b = fights::list(&h.ctx, &h.hub).unwrap()[0]["bosses"][0].clone();
    assert_eq!(
        (b["phase"].as_str(), b["ready"].as_bool(), b["confirmed"].as_bool()),
        (Some("build"), Some(true), Some(false))
    );
    let line = |v: &Value| v["log"].as_array().unwrap().iter().find(|l| l["role"] == "phase").cloned();
    let l = line(&h.hub.view(&k).unwrap()).expect("a phase line");
    assert_eq!((l["text"].as_str(), l["xp"].as_i64()), (Some("plan>build"), Some(60)));
    set(json!({"phase": "plan"}));
    set(json!({"phase": "build"}));
    let v = h.hub.view(&k).unwrap();
    let xp: Vec<_> = v["log"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|l| l["role"] == "phase")
        .map(|l| l["xp"].as_i64().unwrap())
        .collect();
    assert_eq!(xp, [60, 0, 0], "the second way forward pays nothing");
}

#[tokio::test]
async fn a_doing_ticket_in_no_fight_gets_a_solo_fight_and_leaves_it_when_closed_elsewhere() {
    let h = harness();
    let k = ticket(&h, "t", "- [ ] a\n- [x] b");
    let other = ticket(&h, "still todo", "");
    let conn = h.ctx.db().unwrap();
    conn.execute("UPDATE tickets SET status='doing' WHERE key=?", [&k]).unwrap();
    let f = fights::list(&h.ctx, &h.hub).unwrap();
    assert_eq!(f.as_array().unwrap().len(), 1);
    let boss = &f[0]["bosses"][0];
    assert_eq!(
        (boss["key"].as_str(), boss["agent"].as_bool(), boss["title"].as_str()),
        (Some(k.as_str()), Some(false), Some("t"))
    );
    assert_eq!(boss["objectives"], json!({"done": 1, "total": 2}));
    assert_eq!(boss["session"], json!({"state": "solo"}));
    // stable ids: asking again does not make another fight
    assert_eq!(fights::list(&h.ctx, &h.hub).unwrap()[0]["id"], f[0]["id"]);
    tickets::close(&conn, &k, None, "").unwrap();
    assert!(fights::list(&h.ctx, &h.hub).unwrap().as_array().unwrap().is_empty());
    let ended: Option<String> = conn.query_row("SELECT ended FROM fights WHERE id=1", [], |r| r.get(0)).unwrap();
    assert!(ended.is_some());
    assert!(!other.is_empty());
}

#[tokio::test]
async fn joining_puts_the_ticket_in_doing_and_starts_a_claude_session_unless_it_fights_alone() {
    let h = harness();
    let (a, b, c) = (ticket(&h, "one", "body"), ticket(&h, "two", ""), ticket(&h, "mail", ""));
    h.fake.configure(|c| c.hold = true);
    let r = join(&h, &a, None, true).await.unwrap();
    assert_eq!((r["fight"].as_i64(), r["agent"].as_bool()), (Some(1), Some(true)));
    assert_eq!(tickets::get(&h.ctx.db().unwrap(), &a).unwrap().status, "doing");
    assert_eq!(state(&h, &a), "working", "seeded with its ticket at once");
    assert!(h.fake.params("session/prompt")[0]["prompt"][0]["text"].as_str().unwrap().contains("body"));
    // a second boss joins the first's fight; a third fights alone in a new one
    join(&h, &b, Some(1), true).await.unwrap();
    let r = join(&h, &c, None, false).await.unwrap();
    assert_eq!((r["fight"].as_i64(), r["agent"].as_bool()), (Some(2), Some(false)));
    assert_eq!(h.fake.spawns(), 2, "no session for the solo boss");
    let f = fights::list(&h.ctx, &h.hub).unwrap();
    let keys = |i: usize| {
        f[i]["bosses"].as_array().unwrap().iter().map(|b| b["key"].as_str().unwrap().to_string()).collect::<Vec<_>>()
    };
    assert_eq!((keys(0), keys(1)), (vec![a.clone(), b.clone()], vec![c.clone()]));
    assert_eq!(f[0]["bosses"][0]["session"]["state"], "working");
    // moving a boss to another fight empties and ends the old one
    join(&h, &c, Some(1), false).await.unwrap();
    let f = fights::list(&h.ctx, &h.hub).unwrap();
    assert_eq!((f.as_array().unwrap().len(), f[0]["bosses"].as_array().unwrap().len()), (1, 3));
    // refusals
    assert!(is::<NotFound>(&join(&h, "DEM-99", None, false).await.unwrap_err()));
    assert!(is::<NotFound>(&join(&h, &a, Some(77), false).await.unwrap_err()));
    tickets::close(&h.ctx.db().unwrap(), &b, None, "").unwrap();
    assert!(is::<Conflict>(&join(&h, &b, None, false).await.unwrap_err()));
}

#[tokio::test]
async fn a_claude_boss_cannot_join_while_tmux_has_the_ticket() {
    let h = harness();
    let k = ticket(&h, "t", "");
    let conn = h.ctx.db().unwrap();
    conn.execute("INSERT INTO sessions(id,repo,cwd,state) VALUES('hook-1','demo','/tmp','turn')", []).unwrap();
    conn.execute("UPDATE tickets SET session='hook-1' WHERE key=?", [&k]).unwrap();
    let e = join(&h, &k, None, true).await.unwrap_err();
    assert!(is::<Conflict>(&e), "{e:#}");
    assert_eq!(tickets::get(&conn, &k).unwrap().status, "todo", "nothing changed");
    assert!(conn.query_row("SELECT count(*) FROM bosses", [], |r| r.get::<_, i64>(0)).unwrap() == 0);
}

#[tokio::test]
async fn fleeing_stops_the_session_and_files_the_ticket_where_the_user_chose() {
    let h = harness();
    let (a, b) = (ticket(&h, "one", ""), ticket(&h, "two", ""));
    join(&h, &a, None, true).await.unwrap();
    join(&h, &b, None, true).await.unwrap();
    let e = flee(&h, &a, "done").await.unwrap_err();
    assert!(e.to_string().contains("canceled|todo|backlog"));
    for (k, to) in [(&a, "backlog"), (&b, "canceled")] {
        flee(&h, k, to).await.unwrap();
        assert!(!h.hub.is_live(k));
    }
    let conn = h.ctx.db().unwrap();
    assert_eq!(tickets::get(&conn, &a).unwrap().status, "backlog");
    assert_eq!(tickets::get(&conn, &b).unwrap().status, "canceled");
    assert!(fights::list(&h.ctx, &h.hub).unwrap().as_array().unwrap().is_empty());
    assert!(tickets::events(&conn, &a).unwrap().iter().any(|e| e["kind"] == "fled"));
    assert_eq!(h.hub.view(&a).unwrap()["state"], "ended", "its conversation stays resumable");
}

#[tokio::test]
async fn defeating_closes_the_ticket_pays_item_xp_stops_the_session_and_signals_the_round() {
    let h = harness();
    let (a, b) = (ticket(&h, "one", ""), ticket(&h, "two", ""));
    start_round(&h, &[&a, &b]);
    join(&h, &a, None, true).await.unwrap();
    join(&h, &b, Some(1), true).await.unwrap();
    defeat(&h, &a).await.unwrap();
    let conn = h.ctx.db().unwrap();
    assert_eq!(tickets::get(&conn, &a).unwrap().status, "done");
    assert!(!h.hub.is_live(&a));
    let xp: i64 = conn
        .query_row("SELECT COALESCE(SUM(amount),0) FROM xp WHERE ref=?", [format!("adhd:{a}")], |r| r.get(0))
        .unwrap();
    assert_eq!(xp, 10);
    assert!(signals(&h).contains(&format!("defeat:{a}")), "{:?}", signals(&h));
    let f = fights::list(&h.ctx, &h.hub).unwrap();
    assert_eq!(f.as_array().unwrap().iter().flat_map(|f| f["bosses"].as_array().unwrap()).count(), 1);
    // the round counts it as defeated
    let round = focus::active_round(&conn, h.ctx.now(), true).unwrap().unwrap();
    assert_eq!(round["defeated"], json!([a]));
}

#[tokio::test]
async fn starting_a_session_for_a_solo_boss_makes_it_a_claude_boss() {
    let h = harness();
    let a = ticket(&h, "one", "");
    join(&h, &a, None, false).await.unwrap();
    h.hub.start(&a, StartArgs::default()).await.unwrap();
    let f = fights::list(&h.ctx, &h.hub).unwrap();
    assert_eq!(f[0]["bosses"][0]["agent"].as_bool(), Some(true));
}

#[tokio::test]
async fn fights_survive_a_hub_rebuild_and_their_bosses_show_as_ended_until_acted_on() {
    let h = harness();
    let (a, b) = (ticket(&h, "one", ""), ticket(&h, "two", ""));
    join(&h, &a, None, true).await.unwrap();
    join(&h, &b, Some(1), false).await.unwrap();
    until_state(&h, &a, "turn").await;
    let hub = Hub::new(h.ctx.clone(), h.fake.spawn());
    hub.recover().unwrap();
    let f = fights::list(&h.ctx, &hub).unwrap();
    assert_eq!(f.as_array().unwrap().len(), 1);
    let bosses = f[0]["bosses"].as_array().unwrap();
    assert_eq!((bosses[0]["agent"].as_bool(), bosses[0]["session"]["state"].as_str()), (Some(true), Some("ended")));
    assert_eq!((bosses[1]["agent"].as_bool(), bosses[1]["session"]["state"].as_str()), (Some(false), Some("solo")));
    assert_eq!(h.fake.spawns(), 1);
    hub.prompt(&a, "welcome back").await.unwrap();
    assert_eq!(h.fake.spawns(), 2, "the first action brings the session back");
}

// ---- through the real routes

fn app(fake: &Fake) -> (Dir, Arc<AppState>, axum::Router) {
    let d = Dir::new();
    let state = AppState::with_spawn(Ctx::for_test(d.path(), Tmux::private("acp-http")), fake.spawn());
    let r = router(state.clone());
    (d, state, r)
}

const H: Option<&str> = Some("localhost:1");

#[tokio::test]
async fn the_routes_drive_a_session_from_start_to_stop() {
    let fake = Fake::default();
    let (_d, s, r) = app(&fake);
    let k = tickets::create(
        &s.ctx.db().unwrap(),
        NewTicket { repo: "demo".into(), title: "route me".into(), body: "- [ ] one".into(), ..Default::default() },
    )
    .unwrap();
    fake.configure(|c| {
        c.hold = true;
        c.updates = vec![chunk("[[status]] reading\n[[say]] hi")];
    });
    let p = |s: &str| format!("/api/acp/{k}/{s}");
    let (st, v) = send(&r, req("GET", &format!("/api/acp/{k}"), H, false, "")).await;
    assert_eq!((st, v["state"].as_str()), (StatusCode::OK, Some("none")));
    let (st, _) = send(&r, req("POST", &p("start"), H, false, "{}")).await;
    assert_eq!(st, StatusCode::FORBIDDEN, "guarded like every write");
    let (st, v) = send(&r, req("POST", &p("start"), H, true, "")).await;
    assert_eq!((st, v["state"].as_str()), (StatusCode::OK, Some("working")));
    until("the status line", || fake.params("session/prompt").len() == 1).await;
    let (_, v) = send(&r, req("GET", &format!("/api/acp/{k}"), H, false, "")).await;
    assert_eq!(v["session"], "fake-1");
    for _ in 0..100 {
        let (_, v) = send(&r, req("GET", &format!("/api/acp/{k}"), H, false, "")).await;
        if v["status"] == "reading" {
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    let (st, v) = send(&r, req("POST", &p("prompt"), H, true, r#"{"text":"more"}"#)).await;
    assert_eq!((st, v["error"].as_str()), (StatusCode::CONFLICT, Some("a turn is already running")));
    let (st, _) = send(&r, req("POST", &p("prompt"), H, true, r#"{"text":" "}"#)).await;
    assert_eq!(st, StatusCode::BAD_REQUEST);
    let (st, _) = send(&r, req("POST", &p("permission"), H, true, r#"{}"#)).await;
    assert_eq!(st, StatusCode::BAD_REQUEST);
    let (st, v) = send(&r, req("POST", &p("permission"), H, true, r#"{"optionId":"allow"}"#)).await;
    assert_eq!((st, v["error"].as_str()), (StatusCode::CONFLICT, Some("no pending permission")));
    let (st, _) = send(&r, req("POST", &p("start"), H, true, r#"{"prompt":"x"}"#)).await;
    assert_eq!(st, StatusCode::CONFLICT, "start with a prompt is a prompt, and a turn is running");
    let (st, v) = send(&r, req("POST", &p("cancel"), H, true, "")).await;
    assert_eq!((st, v["state"].as_str()), (StatusCode::OK, Some("working")));
    until("the cancel", || fake.params("session/cancel").len() == 1).await;
    // the tmux tool refuses while the session runs
    let (st, e) = send(&r, req("POST", "/api/tools/ticket.start", H, true, &format!(r#"{{"key":"{k}"}}"#))).await;
    assert_eq!(st, StatusCode::CONFLICT, "{e}");
    let (st, v) = send(&r, req("POST", &p("stop"), H, true, "")).await;
    assert_eq!((st, v["state"].as_str(), v["resumable"].as_bool()), (StatusCode::OK, Some("ended"), Some(true)));
    let (st, _) = send(&r, req("POST", "/api/acp/DEM-99/start", H, true, "")).await;
    assert_eq!(st, StatusCode::NOT_FOUND);
    let (st, _) = send(&r, req("POST", "/api/acp/DEM-99/prompt", H, true, r#"{"text":"x"}"#)).await;
    assert_eq!(st, StatusCode::NOT_FOUND);
    let (st, _) = send(&r, req("POST", &p("start"), H, true, "{bad")).await;
    assert_eq!(st, StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn closing_the_ticket_from_the_cli_stops_its_session_on_the_next_tick() {
    let fake = Fake::default();
    let (_d, s, r) = app(&fake);
    let k = tickets::create(
        &s.ctx.db().unwrap(),
        NewTicket { repo: "demo".into(), title: "t".into(), ..Default::default() },
    )
    .unwrap();
    send(&r, req("POST", &format!("/api/acp/{k}/start"), H, true, "")).await;
    until("idle", || s.acp.get(&k).is_some_and(|x| x.json()["state"] == "turn")).await;
    // another process: no daemon, no hub
    let cli = Ctx::for_test(_d.path(), Tmux::private("acp-cli"));
    assert!(cli.hub().is_err());
    tools::call(&cli, "ticket.close", json!({"key": k})).unwrap();
    s.expire();
    let (_, v) = send(&r, req("GET", &format!("/api/acp/{k}"), H, false, "")).await;
    assert_eq!(v["state"], "ended");
    assert!(!is_live(&s.ctx.db().unwrap(), &k));
}

#[tokio::test]
async fn fight_tools_run_through_the_daemon_and_the_fights_route_lists_them() {
    let fake = Fake::default();
    let (_d, s, r) = app(&fake);
    let conn = s.ctx.db().unwrap();
    let mk = |t: &str, body: &str| {
        tickets::create(
            &conn,
            NewTicket {
                repo: "demo".into(),
                title: t.into(),
                body: body.into(),
                project: Some("P".into()),
                ..Default::default()
            },
        )
        .unwrap()
    };
    let (a, b) = (mk("first", "- [ ] x\n- [x] y"), mk("mail", ""));
    fake.configure(|c| {
        c.hold = true;
        c.updates = vec![chunk("[[status]] reading\n[[say]] hello there")];
    });
    let (st, v) = send(&r, req("POST", "/api/tools/fight.join", H, true, &format!(r#"{{"key":"{a}"}}"#))).await;
    assert_eq!((st, v["fight"].as_i64(), v["agent"].as_bool()), (StatusCode::OK, Some(1), Some(true)), "{v}");
    let (st, v) =
        send(&r, req("POST", "/api/tools/fight.join", H, true, &format!(r#"{{"key":"{b}","fight":1,"agent":false}}"#)))
            .await;
    assert_eq!((st, v["fight"].as_i64()), (StatusCode::OK, Some(1)), "{v}");
    let (st, _) =
        send(&r, req("POST", "/api/tools/fight.join", H, true, &format!(r#"{{"key":"{b}","agent":"yes"}}"#))).await;
    assert_eq!(st, StatusCode::BAD_REQUEST);
    let (st, _) = send(&r, req("POST", "/api/tools/fight.join", H, true, r#"{"key":"DEM-99"}"#)).await;
    assert_eq!(st, StatusCode::NOT_FOUND);
    until("the stream", || s.acp.get(&a).is_some_and(|x| x.json()["status"] == "reading")).await;
    let (st, f) = send(&r, req("GET", "/api/fights", H, false, "")).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(f.as_array().unwrap().len(), 1);
    let (boss, solo) = (&f[0]["bosses"][0], &f[0]["bosses"][1]);
    assert_eq!(
        (boss["key"].as_str(), boss["agent"].as_bool(), boss["status"].as_str()),
        (Some(a.as_str()), Some(true), Some("doing"))
    );
    assert_eq!(boss["objectives"], json!({"done": 1, "total": 2}));
    assert_eq!(
        (boss["session"]["state"].as_str(), boss["session"]["status"].as_str()),
        (Some("working"), Some("reading"))
    );
    assert_eq!(boss["session"]["segments"][1]["text"], "hello there");
    assert_eq!(solo["session"], json!({"state": "solo"}));
    if let Some(out) = std::env::var_os("FIGHTS_SAMPLE_OUT") {
        std::fs::write(out, serde_json::to_string_pretty(&f).unwrap() + "\n").unwrap();
    }
    let (st, v) =
        send(&r, req("POST", "/api/tools/fight.flee", H, true, &format!(r#"{{"key":"{b}","status":"todo"}}"#))).await;
    assert_eq!((st, v["status"].as_str()), (StatusCode::OK, Some("todo")));
    let (st, v) = send(&r, req("POST", "/api/tools/fight.defeat", H, true, &format!(r#"{{"key":"{a}"}}"#))).await;
    assert_eq!((st, v["status"].as_str()), (StatusCode::OK, Some("done")));
    assert!(!fake.received().is_empty() && !s.acp.is_live(&a));
    let (_, f) = send(&r, req("GET", "/api/fights", H, false, "")).await;
    assert!(f.as_array().unwrap().is_empty());
    let (_, hb) = send(&r, req("GET", "/api/health", H, false, "")).await;
    assert_eq!(hb["acp"], json!({"bin": null, "usable": false}));
}

#[tokio::test]
async fn fight_tools_without_a_daemon_say_so() {
    let d = Dir::new();
    let ctx = Ctx::for_test(d.path(), Tmux::private("acp-nod"));
    let k =
        tickets::create(&ctx.db().unwrap(), NewTicket { repo: "demo".into(), title: "t".into(), ..Default::default() })
            .unwrap();
    let e = tools::call(&ctx, "fight.join", json!({"key": k})).unwrap_err();
    assert!(e.to_string().contains("hosted by ADHDev daemon"), "{e:#}");
    // a solo boss needs no session
    tools::call(&ctx, "fight.join", json!({"key": k, "agent": false})).unwrap();
    tools::call(&ctx, "fight.flee", json!({"key": k, "status": "todo"})).unwrap();
}

#[tokio::test]
async fn quest_start_runs_the_giver_in_the_project_repo_and_reuses_a_live_one() {
    let fake = Fake::default();
    let (_d, s, r) = app(&fake);
    let conn = s.ctx.db().unwrap();
    tickets::remember_repo(&conn, "/tmp").unwrap();
    conn.execute("INSERT INTO projects(name, repo) VALUES('PSA', 'tmp')", []).unwrap();
    let go = |body: &'static str| send(&r, req("POST", "/api/tools/quest.start", H, true, body));
    let (st, v) = go(r#"{"project":"PSA","minutes":40}"#).await;
    assert_eq!((st, v["key"].as_str(), v["cwd"].as_str()), (StatusCode::OK, Some("quest:PSA"), Some("/tmp")), "{v}");
    let text = fake.params("session/new")[0]["systemPrompt"]["content"][0]["text"].as_str().unwrap().to_string();
    assert!(text.contains("40-minute") && text.contains("Do not change code"));
    let (st, _) = go(r#"{"project":"PSA"}"#).await;
    assert_eq!((st, fake.params("session/new").len()), (StatusCode::OK, 1), "reused");
    let (_, v) = go("{}").await;
    assert_eq!(v["key"], "quest:home");
    let (st, _) = go(r#"{"minutes":0}"#).await;
    assert_eq!(st, StatusCode::BAD_REQUEST);
}

async fn thread(r: &axum::Router, key: &str, query: &str) -> Value {
    let (st, v) = send(r, req("GET", &format!("/api/acp/{key}/thread{query}"), H, false, "")).await;
    assert_eq!(st, StatusCode::OK, "{v}");
    v
}

fn stored(s: &AppState) -> usize {
    s.ctx.db().unwrap().query_row("SELECT count(*) FROM acp_turns", [], |r| r.get::<_, usize>(0)).unwrap()
}

/// A ticket with a started session whose seed turn has been stored.
async fn with_seed(fake: &Fake, s: &AppState, r: &axum::Router) -> String {
    let k = tickets::create(
        &s.ctx.db().unwrap(),
        NewTicket { repo: "demo".into(), title: "t".into(), body: "the body".into(), ..Default::default() },
    )
    .unwrap();
    fake.configure(|c| {
        c.updates = vec![
            chunk("first\n\n    indented "),
            json!({"sessionUpdate": "tool_call", "toolCallId": "t1", "title": "Read it", "kind": "read", "status": "completed"}),
            chunk("then more"),
        ]
    });
    send(r, req("POST", &format!("/api/acp/{k}/start"), H, true, "")).await;
    until("the seed turn", || stored(s) == 1).await;
    k
}

#[tokio::test]
async fn a_turn_is_stored_and_served_newest_first_then_paged_with_before() {
    let fake = Fake::default();
    let (_d, s, r) = app(&fake);
    let k = with_seed(&fake, &s, &r).await;
    for (n, text) in ["two", "three"].iter().enumerate() {
        let (st, _) =
            send(&r, req("POST", &format!("/api/acp/{k}/prompt"), H, true, &format!(r#"{{"text":"{text}"}}"#))).await;
        assert_eq!(st, StatusCode::OK);
        until("the turn", || stored(&s) == n + 2).await;
    }
    let v = thread(&r, &k, "").await;
    let turns = v["turns"].as_array().unwrap();
    let got: Vec<_> =
        turns.iter().map(|t| (t["kind"].as_str().unwrap(), t["prompt"].as_str().unwrap().to_string())).collect();
    assert_eq!(v["more"], false);
    assert_eq!(got[..2], [("user", "three".to_string()), ("user", "two".to_string())]);
    assert_eq!(got[2].0, "seed");
    assert!(got[2].1.contains("the body"));
    let seed = &turns[2];
    assert_eq!(seed["reply"], "first\n\n    indented then more", "raw reply, whitespace intact");
    assert_eq!(seed["stop_reason"], "end_turn");
    assert_eq!(seed["tools"][0]["title"], "Read it");
    assert_eq!(seed["tools"][0]["offset"], "first\n\n    indented ".len());
    assert!(seed["error"].is_null() && seed["round"].is_null());
    if let Some(out) = std::env::var_os("THREAD_SAMPLE_OUT") {
        std::fs::write(out, serde_json::to_string_pretty(&v).unwrap() + "\n").unwrap();
    }
    // pages: two newest, then the rest before the last id seen
    let v = thread(&r, &k, "?limit=2").await;
    assert_eq!((v["turns"].as_array().unwrap().len(), v["more"].as_bool()), (2, Some(true)));
    let last = v["turns"][1]["id"].as_i64().unwrap();
    let v = thread(&r, &k, &format!("?limit=2&before={last}")).await;
    assert_eq!(
        (v["turns"].as_array().unwrap().len(), v["more"].as_bool(), v["turns"][0]["kind"].as_str()),
        (1, Some(false), Some("seed"))
    );
    // a limit of zero or beyond the cap is clamped, another session has no turns
    assert_eq!(thread(&r, &k, "?limit=0").await["turns"].as_array().unwrap().len(), 1);
    assert_eq!(thread(&r, "DEM-99", "").await, json!({"turns": [], "more": false}));
}

#[tokio::test]
async fn the_seed_turn_shows_the_ticket_body_and_a_given_shown_text_is_stored() {
    let fake = Fake::default();
    let (_d, s, r) = app(&fake);
    let k = with_seed(&fake, &s, &r).await;
    let v = thread(&r, &k, "").await;
    assert_eq!(v["turns"][0]["shown"], "the body");
    let hub = Hub::new(s.ctx.clone(), fake.spawn());
    let k2 = tickets::create(
        &s.ctx.db().unwrap(),
        NewTicket { repo: "demo".into(), title: "u".into(), body: "b".into(), ..Default::default() },
    )
    .unwrap();
    hub.start(&k2, StartArgs { prompt: Some("full prompt".into()), shown: Some("short".into()), ..Default::default() })
        .await
        .unwrap();
    until("the second turn", || stored(&s) == 2).await;
    let v = hub.thread(&s.ctx.db().unwrap(), &k2, None, None).unwrap();
    assert_eq!(
        (v["turns"][0]["prompt"].as_str(), v["turns"][0]["shown"].as_str()),
        (Some("full prompt"), Some("short"))
    );
    hub.prompt_shown(&k2, "brief + question", Some("question".into())).await.unwrap();
    until("the third turn", || stored(&s) == 3).await;
    let v = hub.thread(&s.ctx.db().unwrap(), &k2, None, None).unwrap();
    let last = v["turns"].as_array().unwrap().iter().find(|t| t["prompt"] == "brief + question").unwrap().clone();
    assert_eq!(last["shown"], "question", "a prompt's shown text is stored");
}

#[tokio::test]
async fn the_thread_survives_a_hub_rebuild() {
    let fake = Fake::default();
    let (_d, s, r) = app(&fake);
    let k = with_seed(&fake, &s, &r).await;
    let hub = Hub::new(s.ctx.clone(), fake.spawn());
    assert!(hub.get(&k).is_none());
    let v = hub.thread(&s.ctx.db().unwrap(), &k, None, None).unwrap();
    assert_eq!(v["turns"].as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn a_turn_names_the_round_it_fell_in() {
    let fake = Fake::default();
    let (_d, s, r) = app(&fake);
    let k = with_seed(&fake, &s, &r).await;
    tokio::time::sleep(Duration::from_millis(20)).await;
    tools::call(&s.ctx, "round.start", json!({"planned_min": 25, "lineup": [&k]})).unwrap();
    tokio::time::sleep(Duration::from_millis(20)).await;
    send(&r, req("POST", &format!("/api/acp/{k}/prompt"), H, true, r#"{"text":"in the round"}"#)).await;
    until("the turn", || stored(&s) == 2).await;
    let v = thread(&r, &k, "").await;
    assert_eq!(v["turns"][0]["round"], 1);
    assert!(v["turns"][1]["round"].is_null(), "the seed came before the round");
}

#[tokio::test]
async fn an_agent_that_exits_mid_turn_stores_the_partial_reply_and_the_error() {
    let fake = Fake::default();
    let (_d, s, r) = app(&fake);
    let k = tickets::create(
        &s.ctx.db().unwrap(),
        NewTicket { repo: "demo".into(), title: "t".into(), ..Default::default() },
    )
    .unwrap();
    fake.configure(|c| {
        c.hold = true;
        c.updates = vec![chunk("half a rep")];
    });
    send(&r, req("POST", &format!("/api/acp/{k}/start"), H, true, "")).await;
    until("the partial reply", || s.acp.get(&k).is_some_and(|x| x.json()["message"] == "half a rep")).await;
    fake.crash();
    until("the stored turn", || stored(&s) == 1).await;
    let v = thread(&r, &k, "").await;
    assert_eq!(
        (v["turns"][0]["reply"].as_str(), v["turns"][0]["error"].as_str()),
        (Some("half a rep"), Some("agent exited"))
    );
    assert!(v["turns"][0]["stop_reason"].is_null());
    tokio::time::sleep(Duration::from_millis(50)).await;
    assert_eq!(stored(&s), 1, "the turn is stored once");
}

#[tokio::test]
async fn focus_reaches_the_seed() {
    let fake = Fake::default();
    let (_d, s, r) = app(&fake);
    let k = tickets::create(
        &s.ctx.db().unwrap(),
        NewTicket { repo: "demo".into(), title: "t".into(), body: "the body".into(), ..Default::default() },
    )
    .unwrap();
    let (st, v) = send(
        &r,
        req(
            "POST",
            "/api/tools/fight.join",
            H,
            true,
            &format!(r#"{{"key":"{k}","focus":["fix the parser","add a test"]}}"#),
        ),
    )
    .await;
    assert_eq!(st, StatusCode::OK, "{v}");
    until_prompts(&fake, 1).await;
    let text = fake.params("session/prompt")[0]["prompt"][0]["text"].as_str().unwrap().to_string();
    assert!(text.ends_with("the body\n\nThis round, go after:\n- fix the parser\n- add a test"), "{text}");
    let (st, _) =
        send(&r, req("POST", "/api/tools/fight.join", H, true, &format!(r#"{{"key":"{k}","focus":"nope"}}"#))).await;
    assert_eq!(st, StatusCode::BAD_REQUEST);
}

async fn tool(r: &axum::Router, name: &str, body: &str) -> (StatusCode, Value) {
    send(r, req("POST", &format!("/api/tools/{name}"), H, true, body)).await
}

#[tokio::test]
async fn task_start_files_a_ticket_in_the_project_and_shows_the_prompt() {
    let fake = Fake::default();
    let (_d, s, r) = app(&fake);
    let conn = s.ctx.db().unwrap();
    tickets::remember_repo(&conn, "/tmp").unwrap();
    conn.execute("INSERT INTO projects(name, repo) VALUES('PSA', 'tmp')", []).unwrap();
    let (st, v) = tool(&r, "task.start", r#"{"prompt":"\n  add a login page\nwith oauth","project":"PSA"}"#).await;
    assert_eq!(st, StatusCode::OK, "{v}");
    let k = v["key"].as_str().unwrap();
    let t = tickets::get(&conn, k).unwrap();
    assert_eq!((t.project.as_deref(), t.repo.as_str(), t.title.as_str()), (Some("PSA"), "tmp", "add a login page"));
    assert_eq!(t.body, "add a login page\nwith oauth");
    let fights = fights::list(&s.ctx, &s.acp).unwrap();
    assert_eq!(fights[0]["id"], v["fight"]);
    assert_eq!(fights[0]["bosses"][0]["key"], k);
    until_prompts(&fake, 1).await;
    let sent = fake.params("session/prompt")[0]["prompt"][0]["text"].as_str().unwrap().to_string();
    assert!(sent.starts_with("add a login page") && sent.contains(&format!("ticket.update '{{\"key\":\"{k}\"")));
    assert!(!sent.contains("set_project"));
    until("the seed turn", || stored(&s) == 1).await;
    assert_eq!(thread(&r, k, "").await["turns"][0]["shown"], "add a login page\nwith oauth");
    assert_eq!(
        thread(&r, k, "").await["turns"][0]["kind"],
        "seed",
        "the prompt plus ADHDev's instructions is a briefing"
    );
    // a project without a repo is refused, and leaves no ticket behind
    let (st, _) = tool(&r, "task.start", r#"{"prompt":"x","project":"Nowhere"}"#).await;
    assert_eq!((st, tickets::all(&conn).unwrap().len()), (StatusCode::BAD_REQUEST, 1));
}

#[tokio::test]
async fn task_start_without_a_project_goes_to_inbox_and_the_pick_relaunches_in_the_projects_repo() {
    let fake = Fake::default();
    let (_d, s, r) = app(&fake);
    let conn = s.ctx.db().unwrap();
    tickets::remember_repo(&conn, "/tmp").unwrap();
    conn.execute("INSERT INTO projects(name, repo) VALUES('PSA', 'tmp')", []).unwrap();
    let (st, v) = tool(&r, "task.start", r#"{"prompt":"fix the thing"}"#).await;
    assert_eq!(st, StatusCode::OK, "{v}");
    let k = v["key"].as_str().unwrap().to_string();
    let t = tickets::get(&conn, &k).unwrap();
    assert_eq!((t.project.as_deref(), t.repo.as_str()), (Some("Inbox"), ""));
    until_prompts(&fake, 1).await;
    assert!(fake.params("session/prompt")[0]["prompt"][0]["text"].as_str().unwrap().contains("set_project"));
    let cwd = |c: &Connection| -> String {
        c.query_row("SELECT cwd FROM acp_sessions WHERE key=?", [&k], |r| r.get(0)).unwrap()
    };
    assert_eq!(cwd(&conn), crate::paths::home().to_string_lossy());
    until("the seed turn", || stored(&s) == 1).await;
    let (st, _) = tool(&r, "ticket.set_project", &format!(r#"{{"key":"{k}","project":"PSA"}}"#)).await;
    assert_eq!(st, StatusCode::OK);
    assert_eq!(tickets::get(&conn, &k).unwrap().repo, "tmp");
    until_prompts(&fake, 2).await;
    assert_eq!(cwd(&conn), "/tmp");
    assert_eq!(fake.params("session/new").len(), 2, "fresh, not resumed");
    let text = fake.params("session/prompt")[1]["prompt"][0]["text"].as_str().unwrap().to_string();
    assert!(text.starts_with("fix the thing") && text.contains(&format!("Ticket {k} is now in project PSA")), "{text}");
    until("the relaunch turn", || stored(&s) == 2).await;
    let v = thread(&r, &k, "").await;
    assert!(v["turns"][0]["shown"].is_null());
    assert_eq!(v["turns"][0]["kind"], "seed", "the relaunch is a briefing: Clean shows the prompt once");
    assert_eq!(fights::list(&s.ctx, &s.acp).unwrap().as_array().unwrap().len(), 1, "same fight");
}

#[tokio::test]
async fn the_relaunch_route_restarts_fresh_in_the_tickets_new_repo() {
    // What Claude's own `adhd tool ticket.set_project` asks of the daemon: that CLI process hosts no sessions.
    let fake = Fake::default();
    let (_d, s, r) = app(&fake);
    let conn = s.ctx.db().unwrap();
    tickets::remember_repo(&conn, "/tmp").unwrap();
    let (st, v) = tool(&r, "task.start", r#"{"prompt":"fix the thing"}"#).await;
    assert_eq!(st, StatusCode::OK, "{v}");
    let k = v["key"].as_str().unwrap().to_string();
    until("the seed turn", || stored(&s) == 1).await;
    conn.execute("UPDATE tickets SET repo='tmp', project='PSA' WHERE key=?", [&k]).unwrap();
    conn.execute("UPDATE acp_sessions SET session_id=NULL WHERE key=?", [&k]).unwrap();
    let (st, _) = send(&r, req("POST", &format!("/api/acp/{k}/relaunch"), H, true, r#"{"project":"PSA"}"#)).await;
    assert_eq!(st, StatusCode::OK);
    until_prompts(&fake, 2).await;
    assert_eq!(fake.params("session/new").len(), 2, "fresh, not resumed");
    let cwd: String = conn.query_row("SELECT cwd FROM acp_sessions WHERE key=?", [&k], |r| r.get(0)).unwrap();
    assert_eq!(cwd, "/tmp");
}

#[tokio::test]
async fn the_route_endpoint_serves_the_fold_and_is_empty_for_an_unknown_key() {
    let fake = Fake::default();
    let (_d, s, r) = app(&fake);
    s.ctx
        .db()
        .unwrap()
        .execute(
            "INSERT INTO acp_turns(key,kind,started,ended,prompt,reply) VALUES('DEM-1','user','2026-12-01T10:00:00.000Z',
             '2026-12-01T10:01:00.000Z','go','```changes\nheadline: Done\n- Row | not asked for\nchecked: tests green\n```')",
            [],
        )
        .unwrap();
    let (st, v) = send(&r, req("GET", "/api/acp/DEM-1/route", H, false, "")).await;
    assert_eq!(st, StatusCode::OK, "{v}");
    assert_eq!(v["nodes"][0]["kind"], "steer");
    assert_eq!((v["nodes"][1]["kind"].as_str(), v["nodes"][1]["headline"].as_str()), (Some("leg"), Some("Done")));
    assert_eq!(v["nodes"][2]["ev"], "ok");
    assert_eq!(v["edges"][0], json!({"from": "s1", "to": "l1", "kind": "unasked"}));
    assert_eq!(v["edges"][1]["kind"], "evidence");
    let (st, v) = send(&r, req("GET", "/api/acp/DEM-99/route", H, false, "")).await;
    assert_eq!((st, v), (StatusCode::OK, json!({"nodes": [], "edges": []})));
}

#[tokio::test]
async fn session_branch_seeds_a_child_with_the_turns_up_to_the_branch_point_and_links_both_routes() {
    let fake = Fake::default();
    let (_d, s, r) = app(&fake);
    let conn = s.ctx.db().unwrap();
    tickets::remember_repo(&conn, "/tmp").unwrap();
    conn.execute("INSERT INTO projects(name, repo) VALUES('PSA', 'tmp')", []).unwrap();
    let parent = tickets::create(
        &conn,
        NewTicket {
            repo: "tmp".into(),
            title: "p".into(),
            body: "b".into(),
            project: Some("PSA".into()),
            ..Default::default()
        },
    )
    .unwrap();
    let mut ids = vec![];
    for (i, (said, reply)) in
        [("first ask", "```changes\nheadline: One\n```"), ("second ask", "did two"), ("third ask", "did three")]
            .iter()
            .enumerate()
    {
        conn.execute(
            "INSERT INTO acp_turns(key,kind,started,ended,prompt,reply) VALUES(?,'user',?,?,?,?)",
            params![parent, format!("2026-12-01T10:0{i}:00.000Z"), format!("2026-12-01T10:0{i}:30.000Z"), said, reply],
        )
        .unwrap();
        ids.push(conn.last_insert_rowid());
    }
    let (st, v) = tool(&r, "session.branch", &format!(r#"{{"key":"{parent}","turn":{}}}"#, ids[1])).await;
    assert_eq!(st, StatusCode::OK, "{v}");
    let child = v["key"].as_str().unwrap().to_string();
    let t = tickets::get(&conn, &child).unwrap();
    assert_eq!((t.project.as_deref(), t.repo.as_str()), (Some("PSA"), "tmp"));
    assert_eq!(t.title, format!("Branch of {parent}: second ask"));
    until_prompts(&fake, 1).await;
    let seed = fake.params("session/prompt")[0]["prompt"][0]["text"].as_str().unwrap().to_string();
    assert!(seed.contains("first ask") && seed.contains("did two") && seed.contains("headline: One"), "{seed}");
    assert!(
        !seed.contains("third ask") && !seed.contains("did three"),
        "exactly the turns up to the branch point: {seed}"
    );
    let links: (Option<String>, Option<i64>) = conn
        .query_row("SELECT parent_key, parent_turn FROM acp_sessions WHERE key=?", [&child], |r| {
            Ok((r.get(0)?, r.get(1)?))
        })
        .unwrap();
    assert_eq!(links, (Some(parent.clone()), Some(ids[1])));
    until("the seed turn", || stored(&s) == 4).await;
    let th = thread(&r, &child, "").await;
    assert_eq!(
        (th["turns"][0]["kind"].as_str(), th["turns"][0]["shown"].as_str()),
        (Some("seed"), Some("Branched from {P} at: second ask".replace("{P}", &parent).as_str()))
    );

    let route = |k: String| {
        let r = r.clone();
        async move { send(&r, req("GET", &format!("/api/acp/{k}/route"), H, false, "")).await.1 }
    };
    // the parent's route: a branch node off the leg of the branch point's turn, and nothing else changed
    let up = route(parent.clone()).await;
    let b = up["nodes"].as_array().unwrap().iter().find(|n| n["kind"] == "branch").unwrap();
    assert_eq!(
        (b["key"].as_str(), b["turn"].as_i64(), b["text"].as_str()),
        (Some(child.as_str()), Some(ids[1]), Some(t.title.as_str()))
    );
    let edge = up["edges"].as_array().unwrap().iter().find(|e| e["kind"] == "branch").unwrap();
    assert_eq!(edge["to"], b["id"]);
    assert_eq!(edge["from"], format!("s{}", ids[1]), "turn two has no leg: it hangs off what was said");
    // the child's route: the parent's steps up to the branch point, inherited, then its own
    let down = route(child.clone()).await;
    assert_eq!(down["parent"], parent.as_str());
    let nodes: Vec<(String, bool)> = down["nodes"]
        .as_array()
        .unwrap()
        .iter()
        .map(|n| (n["id"].as_str().unwrap().to_string(), n["inherited"] == true))
        .collect();
    let want = [format!("s{}", ids[0]), format!("l{}", ids[0]), format!("s{}", ids[1])];
    assert_eq!(nodes[..3].iter().map(|n| (n.0.clone(), n.1)).collect::<Vec<_>>(), want.clone().map(|id| (id, true)));
    assert!(nodes[3..].iter().all(|n| !n.1) && nodes.len() == 4, "{nodes:?}");
    assert!(down["edges"]
        .as_array()
        .unwrap()
        .iter()
        .any(|e| e["kind"] == "branch" && e["from"] == want[2] && e["to"] == nodes[3].0.as_str()));
    // a turn that does not exist is refused, and leaves no ticket behind
    let n = tickets::all(&conn).unwrap().len();
    let (st, _) = tool(&r, "session.branch", &format!(r#"{{"key":"{parent}","turn":9999}}"#)).await;
    assert_eq!((st, tickets::all(&conn).unwrap().len()), (StatusCode::NOT_FOUND, n));
}
