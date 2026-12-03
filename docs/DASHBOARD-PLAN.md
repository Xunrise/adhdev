# Cockpit Dash: implementation plan

Implements `DASHBOARD-REQUIREMENTS.md` (branch `proto/dashboard`, commit `b8de1e0`; copied into `docs/` by PR 2). The prototype (`dash/`, `src/acp.rs`, `src/board.rs` and the `http.rs`/`tools.rs`/`db.rs` diffs) is evidence only. The build starts clean from `main`. The proto worktree and branch stay until the last PR merges.

## Decisions (2026-12-02)

1. **TUI and dashboard coexist.** The TUI keeps its tmux queue. The dashboard drives ACP sessions. A ticket has at most one live Claude session of either kind. Starting the second kind is refused with 409 and names the running one.
2. **Secretary sync stays in the Cowork job, with write-back.** The job POSTs to `/api/ingest` as it does now. It also drains a daemon outbox of local changes (done, undone, mirrored) and writes them to Notion, then acks them. The daemon never talks to Notion.
3. **Fights and ACP sessions persist, with lazy resume.** Fights, bosses and ACP session ids live in SQLite. After a daemon restart, bosses show as `ended`. The session is reloaded (ACP `session/load`) the first time the user acts on that boss.
4. **A Claude boss starts working as soon as it joins**, seeded with its ticket. This matches the prototype.
5. **The daemon computes XP and combo.** It records the combo signals it can see (replies, waits, tool calls, defeats). The app posts only the reading credit, because only the app knows about frontmost, visibility and user input. Round XP is computed when the round finishes, so the result no longer depends on app memory. All XP goes into one ledger.
6. **No plugin framework for future minigames.** Each scoring rule is a plain function in `score.rs` that writes to the ledger with its own `kind`. A minigame adds a function and a kind.
7. **Local time.** Day boundaries, "today", overdue and streaks use the Mac's local timezone, computed in the daemon. This needs `chrono` (`clock` feature), the only new runtime dependency. Hand-rolled tz/DST handling is not worth it.
8. **Distribution.** `dash/` stays in this repo. `scripts/dash-app.sh` builds a release binary, wraps it in `Cockpit Dash.app`, ad-hoc signs it (`codesign -s -`) and installs it to `~/Applications`. No notarization (single user, local build). `cockpit install` resolves `claude-agent-acp` through the user's login shell and stores the absolute path in the `acp_bin` setting, so launchd's PATH no longer matters. `/api/health` and `cockpit daemon status` report whether the agent binary is usable.
9. **Mutations go through the tool registry.** Board, fight, focus and round operations are tools, so the CLI, the TUI and Claude sessions get them for free and the app calls `/api/tools/<name>`. Only reads and the stateful ACP channel are bespoke routes.
10. **Polling stays; SSE comes later.** The app polls as the prototype did. Each response carries a `rev`, and the app skips decoding when the `rev` is unchanged. The existing `/api/stream` SSE can carry fights later if the 1 s cadence feels laggy.
11. **Removed:** the MenuBarExtra (not in the requirements), `DASH_START`, `DASH_SNAP` (with its `.req` files and the `WINDOW` print), `DASH_FOCUS_MIN`, `DASH_PORT` and `COCKPIT_ACP_BIN`. Port override for running against a DB copy uses the native `-port 4748` launch argument (`UserDefaults`). The agent binary comes from the `acp_bin` setting.

## Test baseline on `main` (88ad130)

`cargo test --no-fail-fast`: lib 126 pass and 9 fail; `tests/install.rs` 4 pass; `tests/onboard.rs` 1 passes. The 9 failures are the tmux tests: 7 in `panes::tests`, `tui::tests::a_queue_of_another_build_is_replaced…` and `tui::travel::tests::the_queue_travels_and_follows_the_user`.

**Cause: the locale, not the code under test and not a running tmux server.** With `LANG` unset, tmux 3.8 rewrites TAB and non-ASCII characters (`│`) in `-F` / `display -p` output to `_`. `panes_in` (`src/panes.rs:229`) and `replace_stale_queue` split on TAB, so they index out of bounds or find nothing. With `LANG=en_US.UTF-8 LC_CTYPE=UTF-8`, all 9 pass.

The same thing affects production. The launchd plist sets no `LANG`, so the daemon's tmux parsing breaks in the same way. PR 1 fixes this in `tmux.rs`.

## Architecture

```
Cockpit Dash.app (SwiftUI)  ──HTTP 127.0.0.1:4747──▶  cockpit daemon (axum)
  DashCore (pure, tested)                              board.rs   read model, XP ledger, stats
  views                                                score.rs   pure scoring + combo fold
                                                       focus.rs   pomodoro blocks, rounds
                                                       acp/       agent host, fights
Cowork job ──/api/ingest, /api/outbox──▶               items.rs   ingest, mirror, outbox
claude-agent-acp ◀──stdio JSON-RPC── acp/
```

## Daemon

### Modules (`src/`)

| Module | Responsibility |
|---|---|
| `items.rs` | Accounts and external items. `ingest(source, items)` upserts on `(source, ext_id)`, keeps the first `done_at`, and does not overwrite status while an unacked outbox row exists for that item. `mirror(ref, project)` is idempotent and runs in one transaction: ticket, link and `items.ticket`. Outbox: `pending(source)`, `ack(ids)`. |
| `board.rs` | Read model: accounts → projects → items, with `overdue` / `due_this_week` computed against local today. Hides mirror duplicates. Shows done items for 7 days. Also stats (level, XP into the level, streak, today's counters), the activity log for Day/History, and per-client counts. Returns `rev`. |
| `xp.rs` | The ledger. `award(conn, kind, ref, amount, detail)`, `revoke(conn, ref)` for undo, `total`, `by_day`, `log(from, to)`. Kinds: `item`, `focus`, `round`, `prep`. |
| `score.rs` | Pure functions only, with no IO and no clock. Item XP; level curve; streak over local days; combo fold `meter(signals, now)`; `tier(meter)`; round XP; prep XP. Every tuned number is a named `const` here. |
| `focus.rs` | Pomodoro blocks (start, adjust, stop, history, break offer) and rounds (start with a lineup, record signals, finish). The daemon's 1 s tick completes expired blocks, so a round ends even when the app is closed. |
| `acp/mod.rs` | `Hub`: sessions by key (ticket key, or `quest:<project>` for the quest giver, in a separate namespace from ticket keys), start, prompt, permission, cancel, stop, lazy resume. |
| `acp/proto.rs` | JSON-RPC framing and request correlation over any `AsyncRead + AsyncWrite`. Requests time out after 30 s. |
| `acp/view.rs` | Pure fold of `session/update` into `View` (state, message, segments, tools, permission, context `used`/`size`, log). Reply-tag segmentation. Parsing of quest and adventure offers. |
| `acp/fights.rs` | Fights and bosses, persisted. Doing tickets that are in no fight get a solo fight. Join, flee, defeat. |
| `acp/fake.rs` (`#[cfg(test)]`) | A scripted in-process agent over `tokio::io::duplex` (see Tests). |

`tickets::close` remains the single path for closing a ticket. It awards item XP through `xp::award` and stops any ACP session for the ticket, so TUI and CLI closes also count and clean up.

### Seams

- **Agent transport.** `Hub::new(spawn: Spawn)` where `type Spawn = Arc<dyn Fn(&Path /*cwd*/) -> Result<Transport> + Send + Sync>` and `Transport { read, write, child: Option<Child> }`. Production spawns `acp_bin` with piped stdio and logs stderr to `daemon.log`, prefixed with the key. Tests pass a closure that returns a duplex pair driven by `acp::fake`. This one seam replaces `COCKPIT_ACP_BIN`.
- **Clock.** `score.rs` takes `now` as an argument. `focus.rs` and `board.rs` take `now` from `Ctx`: `ctx.now()` is `util::now_ms` by default and can be overridden in `Ctx::for_test`.
- **Transcript lookup.** It is used only for the context fallback when the agent does not send `usage_update`. It goes through `ctx.claude_dir` (already `$HOME`-relative in `Ctx`), so tests point it at a temp dir. `json()` no longer does file IO under the view mutex. The fallback is read once at turn end.
- **Hooks from ACP agents.** The agent's Claude process may fire the global cockpit hooks and register a tmux-style session. ACP children get `COCKPIT_ACP=1` in their environment, and `sessions::handle` ignores events carrying it. This is verified against the real agent in PR 4.
- **Mutual exclusion.** `acp::Hub::start` checks `sessions` for a live hook session on the ticket. `ticket.start` (tmux) checks `Hub::is_live(key)`. Either side returns `Conflict`.

### Error handling

Keep `anyhow` at the edges. Add two typed errors in `http.rs`, because callers branch on them: `NotFound(String)` and `Conflict(String)`. `ApiError::from(anyhow::Error)` downcasts them to 404/409. Everything else stays 400, and join errors stay 500. Request bodies are validated with `str_arg`/`opt_str`-style helpers, with no `unwrap_or` defaults on required fields. No `unwrap()` on mutex locks: use `lock().unwrap_or_else(PoisonError::into_inner)` via one helper. The agent exiting puts the view in `ended` with `error` set, fails pending requests with "agent exited", and logs to stderr. A failed `initialize`/`session/new` removes the session from the map and returns the error.

### API

Reads (GET): `/api/board`, `/api/fights`, `/api/acp/:key`, `/api/focus/history`, `/api/rounds`, `/api/outbox?source=`.

ACP (POST): `/api/acp/:key/start|prompt|permission|cancel|stop`. `prompt` returns 409 while a turn is running; the prototype allowed two concurrent turns.

Ingest (POST): `/api/ingest`, `/api/outbox/ack`.

New tools, each added to `registry_has_every_documented_tool`:

- `ticket.comment`, `ticket.close`
- `item.done`, `item.undo`, `item.mirror`
- `focus.start`, `focus.adjust`, `focus.stop`
- `fight.join`, `fight.flee`, `fight.defeat`
- `round.start`, `round.read` (reading credit), `round.finish` (outcome only; the daemon computes XP)
- `quest.accept`, `adventure.accept`

Each tool runs in one transaction. Today the app chains 3–6 tool calls for these.

### Migrations (renumbered against `main`, which is at v2)

Each migration ships with the PR that needs it:

| v | PR | Content |
|---|---|---|
| 3 | 2 | `accounts(name PK, color)`; `projects.account`; `items(id, source, ext_id, account, project, title, status, due, url, updated, done_at, ticket, UNIQUE(source, ext_id))`; index on `items(ticket)`. |
| 4 | 2 | `xp(id, at, kind, ref, amount, detail)` with indexes on `at` and `ref`. Backfill: one `item` row of 10 XP per existing `closed` event, so history and level do not reset. |
| 5 | 3 | `focus(id, ref, kind, planned_min, started, ended, outcome)` with `outcome` ∈ completed/abandoned/superseded (replaces the prototype's ambiguous `completed=0`); `rounds(id, focus_id, fight, lineup, started, ended, outcome, xp, breakdown)`; `round_signals(round, at, kind, boss, value)`. |
| 6 | 4 | `fights(id, created, ended)`; `bosses(fight, ticket, agent INTEGER, joined, PRIMARY KEY(fight, ticket))`; `acp_sessions(key PK, session_id, cwd, kind, started, ended)`. |
| 7 | 6 | `outbox(id, source, ext_id, op, payload, at, acked)`. |

The migration test is extended. It opens a v2 DB with a closed ticket, migrates it, asserts the XP backfill, and asserts that migrating again changes nothing.

### Behaviour notes

- **Context window:** `used`/`size` come from the agent's `usage_update`. The installed agent sends `size: contextWindowSize`, which handles 1M-context sessions. The fallback is transcript tokens over 200k, marked `estimated: true`.
- **Lazy resume:** `Hub::ensure(key)` is called by prompt, permission and start. It spawns the agent, then calls `session/load` with the stored id when `initialize` advertises `loadSession`. Otherwise it calls `session/new` and logs "previous session could not be resumed". Whether the installed agent advertises `loadSession` is checked at the start of PR 4. Its dist mentions resume/load, but no capability flag was found.
- **Quest offers** are parsed in `acp/view.rs` from the `quest`/`adventure` segments. The prototype's rules: a keyed first line `^[A-Z]{2,5}-\d+:`, objectives from `- ` lines, `why` from the first non-dash line, and an adventure collecting the quests that follow until a `say`/`ask` segment. Offers appear in the view as structured data, so the app does no parsing.
- **Unchanged from the prototype:** the system prompts and the reply-tag set. `> **Warning:**` lines become `warn` segments.

## App (`dash/`)

### Package

- Library target `DashCore`, with no SwiftUI views:
  - `API` (client, `rev` skip, HTTP status checked, typed errors);
  - `Models` (Codable);
  - `Tuning` (every tuned constant);
  - `HoldCharge` (step length by progress, advance, armed, nope, grind);
  - `Formatting` (dates, `mm:ss`);
  - `ChartAggregates` (hourly and 14-day series from the activity log).
- Executable target `CockpitDash`: views, `Juice`, `Sound`, `Haptics`.
- Test target `DashCoreTests` (Swift Testing; Xcode is installed).

### State

- `@Observable` stores, split by update rate, replacing one `ObservableObject` that is observed by about 37 views:
  - `BoardStore` (2 s poll);
  - `FightStore` (1 s poll; per-boss values so one streaming boss does not redraw the others);
  - `Clock` (a 1 s tick read only by the ring, the top bar timer and the combo meter).
- The prototype's `tickFocus` sent `objectWillChange` every second to the whole tree. It is the main suspect for the stutter and does not survive.
- No aggregation in view bodies. Lists, sections and chart series are computed once per `rev`.
- Juice chains use `Task`/`withAnimation(completion:)` instead of nested `asyncAfter` on view state.

### Tuned values pinned in `Tuning` (from the prototype, unchanged)

- **Check:** size 24 in a 196-wide slot; pop 1.3, hover 1.08; stroke 0.16 s; sparks at 30 pt over 0.45 s.
- **Hold:**
  - 160 × 34;
  - arms after ≈ 0.8 s, steps shortening from 0.13 s to 0.04 s;
  - tremble 3 pt at full (every 0.03 s while armed), squeeze 0.06, release pop 1.12;
  - grind gain 0.35+0.65p and frequency 38+70p Hz;
  - "nope" plays when released at p > 0.08; drain spring (0.4, 0.7).
- **Juice:**
  - hover spring (0.22, 0.5) with lift 1.03;
  - press spring (0.16, 0.45) to scale 0.95;
  - the action runs on release (sidebar: on press), then a 0.35 s afterglow;
  - sidebar selection spring (0.22, 0.75);
  - drag under 6 px counts as a click;
  - ripple 0.55 s; 14 sparks;
  - screen spring (0.38, 0.8);
  - bar fill 0.4 s in 8 steps while pressed; on release the fill completes over 0.07 s, then navigation 0.09 s later.
- **Feedback timings:**
  - undo toast 8 s; level-up banner 2.2 s;
  - swipe at |Δx| > 140 and > 2|Δy|;
  - the last 10 s of a block tick.
- **Mana colours:** red below 15 %, amber below 30 %.

### Combo and scoring constants (daemon `score.rs`, pinned by tests)

- **Meter:** range 0…2.2; starts at 0.3; half-life 180 s; tier boundaries 0.5 / 1.0 / 1.6 for ×1 / ×1.5 / ×2 / ×3.
- **Average tier:** time-weighted over the round, in 1 s samples.
- **Unblocking:** +0.35·e^(−wait/90).
- **Steering:**
  - a repeat of the last prompt to that boss scores 0;
  - a lazy reply scores +0.03 (`ok, okay, yes, continue, go, go on, do it, y, k`);
  - anything else scores min(0.25, 0.04·√words);
  - answering a permission request scores +0.03.
- **Juggling:** +0.08.
- **Reading:** +0.004 per credited second; the app credits words/230·60 seconds, gated on 10 s input recency.
- **Outcomes:** +0.01 per completed tool call; +0.3 per defeat.
- **Neglect:** −0.002/s per boss that has waited more than 120 s.
- **Round XP:** round(((2·min(planned, elapsed) + bounties) · avg tier · sweep · completion) + prep).
  - Bounty: 40 per Claude boss, 25 per solo boss, ×1.25 for a boss that had objectives.
  - Sweep: 1 + 0.25·n when the whole lineup is defeated.
  - Completion: 1 when completed; 0.2 when abandoned; 0 for an abandoned round under 5 min.
- **Prep XP:** min(10, prep minutes) + 5 per accepted subtask + 10 per groomed ticket + 15 per chained quest. It is banked into the next round, and the daemon now keeps it in a `prep` ledger row with `round` NULL.
- **Item XP and level:** item 10, flat focus block 25. Level n starts at 50·n·(n−1); `xp_next` is 100·n.
- **Streak:** consecutive local days with XP. A day with only a focus block counts, as in the prototype.
- **Break:** 5 min, or 15 after every 4th completed focus block of the day. The manual Done button follows the same rule. The prototype always offered 5 there; this is a deliberate fix.

## Tests (pin the confirmed behaviour)

- `score.rs`: one test per constant group above.
  - tiers at their boundaries;
  - decay to half after 180 s;
  - clamping at 0 and 2.2;
  - each signal's value;
  - steering repeat and lazy-word cases;
  - neglect after 120 s and not before;
  - round XP: worked examples for full sweep, partial lineup, abandoned at 4 and at 6 min, objectives bonus, prep banking;
  - level boundaries 0/100/300; streak across midnight and DST (local time).
- `items.rs`:
  - ingest upsert keeps the first `done_at`;
  - Secretary statuses pass through;
  - ingest does not overwrite a status with an unacked outbox row;
  - mirror is idempotent and transactional;
  - done/undo of an item, a ticket and a mirrored item (undo touches the linked ticket);
  - outbox pending/ack.
- `board.rs`:
  - mirror duplicates hidden;
  - 7-day done window;
  - overdue and this week against an injected local "today";
  - unknown account becomes "Unassigned" and a ticket without an account becomes "Internal";
  - `rev` changes only when the data changes.
- `xp.rs`: undo revokes; the v4 backfill.
- `focus.rs`:
  - a new block supersedes the open one;
  - the tick completes an expired block;
  - the break offer cadence;
  - a round finishes with XP computed from recorded signals;
  - an abandoned round.
- `acp/view.rs`: fold fixtures for every `session/update` kind; tag segmentation (ported test plus untagged and hook-warning cases); quest/adventure offer parsing (keyed, unkeyed, adventure closed by `say`); context from `usage_update.size`.
- `acp` with the fake agent, through `http::tests::app()` and real routes:
  - start → `initialize` → `session/new` with the ticket in `systemPrompt`;
  - prompt streams chunks and the view is `working`, then `turn`;
  - permission request → options in the view → answer reaches the agent;
  - cancel;
  - a second prompt while working returns 409;
  - agent exit gives `ended` with an error;
  - an `initialize` timeout removes the session;
  - lazy resume calls `session/load` with the stored id, and falls back to `session/new` when the capability is missing;
  - tmux/ACP exclusion returns 409;
  - closing the ticket from the CLI stops the session.
- `acp/fights.rs`: a doing ticket gets a solo fight; join moves a boss between fights; flee sets the chosen status; defeat closes the ticket and awards bounty signals; fights survive a Hub rebuild from the DB.
- `quest.accept` / `adventure.accept`: a keyed quest grooms the existing ticket; an adventure creates the parent and a chain with `blocked_by`, and is all-or-nothing on failure.
- Tool registry and HTTP: new tools are listed; 404/409 mapping; guard on new routes.
- `DashCoreTests`: `HoldCharge` (steps shorten as it fills, arms after about the hold duration, nope threshold); `Tuning` snapshot; API decoding against JSON fixtures captured from the daemon tests; `rev` skip; chart aggregates against fixed logs.
- Gate per PR: `cargo test`, `cargo clippy -- -D warnings`, `cargo fmt --check`, and for app PRs `swift build` plus `swift test` in `dash/`.

## Performance

- Before the battle PR and again at the end, profile the HOME → list → task → battle transitions. Use Instruments with the SwiftUI template (view body counts) plus Animation Hitches, on a DB copy with real volume.
- Target: no hitch over one frame during a transition while a round runs.
- Expected suspects, from the survey:
  - the global 1 s `objectWillChange`;
  - whole-array fight replacement;
  - `Juicy` adding a `GeometryReader` and a zero-distance `DragGesture` to every element;
  - chart aggregation in `body`;
  - 60 fps `TimelineView`s off-screen.
- The remedies are already in the app plan. The profile confirms them or finds the rest. Results are written into the PR description.

## Slicing (PRs, each atomic commits in the repo's `type(scope): summary` style)

Daemon first, so every app PR has a tested API to call.

1. **fix(tmux): run tmux under a UTF-8 locale.** Set `LC_CTYPE=UTF-8` (or pass `-u`, whichever the test proves) in `Tmux::command` and the version probe. This makes the 9 tests green and fixes launchd parsing. Small and independent.
2. **feat(board): accounts, external items, XP ledger and stats.**
   - Add `chrono`, migrations v3–v4, `items.rs`, `xp.rs`, `board.rs` and the `score.rs` item/level/streak functions.
   - Tools `item.*`, `ticket.comment`, `ticket.close`; `GET /api/board`; `/api/ingest`.
   - Copy in `DASHBOARD-REQUIREMENTS.md` and this plan.
3. **feat(focus): pomodoro blocks and rounds scored in the daemon.** Migration v5, `focus.rs`, the combo fold and the round/prep XP in `score.rs`, `focus.*` and `round.*` tools, and expiry in the tick.
4. **feat(acp): host Claude sessions over ACP, with fights.**
   - Migration v6, `acp/*` with the fake agent, fights, lazy resume and mutual exclusion.
   - `COCKPIT_ACP=1` in the hook guard; `acp_bin` setting and install resolution; health check.
   - Daemon-side combo signals from ACP events; tokio `process` and `io-util` features made explicit.
   - Ends with a manual smoke test against the real agent on a DB copy (port 4748).
5. **feat(quest): quest giver and transactional quest/adventure acceptance.**
6. **feat(items): Notion write-back outbox.** Migration v7, `/api/outbox`, `/api/outbox/ack`, and the ingest-protection rule. Also the contract written up in `docs/DASHBOARD-INGEST.md`. The Cowork job's prompt lives outside this repo; the user updates it from that doc.
7. **feat(dash): app foundation.**
   - Package split, `DashCore` (API, models, tuning, slider physics) with tests.
   - Stores; Juice, Sound and Haptics; navigation, sidebar and top bar.
   - `scripts/dash-app.sh`.
8. **feat(dash): lists, task view and new task.** NOW and per-client lists, slide-to-complete, undo, ticket and external task views, mirror, and the new-task sheet.
9. **feat(dash): HOME, Day and History.**
10. **feat(dash): pomodoro and FOCUS stats.**
11. **feat(dash): fights and the battle screen.** Includes fight cards, the Claude panel in the task view, the battle screen, quest/combat logs and the first profiling pass.
12. **feat(dash): rounds.** Prep screen, quest giver UI, round summary, combo meter and reading credit.
13. **perf(dash): profile transitions and fix hitches.** Final pass. Also removes the proto worktree and the `proto/dashboard` branch, after the user confirms.

PRs 2–6 are sequential (shared migrations). PRs 7–8 can start once PR 2 merges; 9–10 after 3; 11–12 after 4–5.

## Out of scope

- The Cowork job itself (it lives outside this repo).
- Moving the TUI to ACP.
- System-wide idle and frontmost-app combo signals (declined).
- SSE for fights.
- Pausing pomodoros.
- Minigames beyond the ledger `kind` seam.
