# ADHDev ladder editor: implementation plan

This plan implements `LADDER-EDITOR-REQUIREMENTS.md`. The prototype on `proto/ladder` is evidence only: it is read and then thrown away. Work happens on a fresh branch off `main`.

## Decisions

1. **Where the state lives.** Units, the pseudocode cache, automatic runs and Shape filing live in the daemon. The app is a view of them.
   - In the prototype the app polled for turn ends ("a few quiet polls"), answered permissions itself and kept the ladder in memory. All three go.
   - The daemon already owns the ACP hub. Its event stream says exactly when a turn ends, and a run keeps going when the app closes.
2. **Data.** Migrations v16 and v17 follow `db.rs`'s append-only `MIGRATIONS`. Each gets a migration test.
   - v16 adds `units`:
     - identity and content: `ticket`, `idx`, `title`, `test_name`, `test_code`, `check_cmd`, `card`, `files`;
     - state: `status` (todo, red, green, stopped), `tries`, `help_level`;
     - what the last run recorded: `red_msg`, `green_msg`, `secs`, `diff`, `change`, `steps` (JSON), `started`, `greened`.
   - v17 adds `pseudo_cache(hash PRIMARY KEY, prompt_version, json, created)`. It replaces the prototype's temp-dir files.
3. **New daemon modules**, instead of growing `tools.rs` (1323 lines). Tools stay registered in `TOOLS` under dotted prefixes:
   - `units.rs`: the `unit.*` tools;
   - `workbench.rs`: `workbench.run`, `workbench.files`;
   - `pseudo.rs`: `pseudo.summarise`;
   - `auto.rs`: `auto.start`, `auto.stop`, `auto.status`;
   - `shape.rs`: `shape.file`.
4. **Calling Claude for summaries.** `pseudo.rs` is the first `claude -p` in the repo. It honours `ADHD_CLAUDE` the way `panes.rs` does, so tests swap in a fake script.
   - Flags come from the prototype: `--model haiku --setting-sources project --tools "" --strict-mcp-config --no-session-persistence --output-format json --json-schema`.
   - The file goes in on stdin, with line numbers.
5. **Parsers live in Rust, next to the data:**
   - Claude's `ROUTE` and `CHANGE` blocks (falling back to the turn's tool calls);
   - Shape's `TASK` block (a field runs until the next field);
   - the first `error[…]` or panic line of a run.

   The app gets parsed fields and never parses a Claude reply itself.
6. **App targets.**
   - `ADHDevCore` gets the pure editor logic, unit-tested with Swift Testing:
     - the fold projection;
     - range validation and the indentation fallback;
     - snapping;
     - LSP message framing;
     - extracting the Done-when asserts and their state after a panic.
   - `ADHDevCore` takes the SwiftTreeSitter, TreeSitterRust and TreeSitterJava dependencies, because snapping needs syntax trees and should be tested. It stays free of UI code.
   - `ADHDev` gets the views: `WorkbenchScreen`, `CodeEditor` (NSTextView on TextKit 1), `LineRuler`, `LSPClient`, `UnitRouteView`, `ShapeView`.
7. **Two Route views.** `RouteCanvas` stays as it is for fight sessions. The unit-by-unit Route is a new, plain list view (`UnitRouteView`) over `units.steps`, because the canvas's steer/leg/gate model doesn't fit "red → steps → green". Its text goes through the existing `MD` renderer.
8. **Skins.** Every editor colour (token kinds, gutter, the current line, the bar's glow) comes from `skin.ink`. If a token kind has no matching ink, `Ink` grows a small `code` palette per skin. `SkinLintTests` must stay green.
9. **Navigation.** A new `Screen.workbench(ticket: String?)` gets a sidebar entry and an `ADHDEV_SCREEN=workbench` debug name. A ticket opens its workbench from the task view.
10. **Install.** `scripts/app-install.sh` copies the SwiftPM resource bundles (`*.bundle` from the build directory) into `Contents/Resources`. Without them the tree-sitter queries fail to load at runtime.

## Gates (every PR)

- `cargo test`
- `cargo clippy --all-targets -- -D warnings`
- `cargo fmt --check`
- For app PRs: `swift build` and `swift test` in `app/`.
- For UI PRs: drive the app through the debug hooks and attach screenshots.

## PR 1: feat(daemon): units and the unit.* tools

- Migration v16 and its test.
- Tools `unit.add`, `unit.update`, `unit.list` (by ticket, in order) and `unit.delete`, with `units.rs` holding the row ↔ JSON mapping.
- Tests: an add/list/update round trip; missing arguments error; `idx` order is stable after a delete.

## PR 2: feat(daemon): workbench.run and workbench.files

- `workbench.run {ticket, kind: unit|check|test|lint, test?}` runs in the ticket's repo (`tickets::repo_path`).
  - It returns the exit status, the output tail, the seconds taken and `first_error`.
  - The commands come from the repo's language. Only Cargo is known for now; any other repo gets an error saying so.
- `workbench.files {ticket}` lists the repo's files with `git ls-files --cached --others --exclude-standard`.
- Tests:
  - `first_error` on cargo compile-error, panic and pass fixtures;
  - a run in a tempdir crate.

## PR 3: feat(daemon): pseudo.summarise

- Migration v17 and its test.
- `pseudo.summarise {path}` reads the file and hashes the prompt version plus the content.
  - On a cache hit it returns the cached result with `cached: true`.
  - On a miss it calls `claude -p` and returns `{summary, nodes, secs, cached}`.
  - A timeout or a non-JSON reply is an error the app shows as "fallback".
- Tests:
  - a fake `ADHD_CLAUDE` script returns canned JSON: a miss stores it, a hit doesn't call the script (the script counts its calls in a file);
  - a garbage reply errors.

## PR 4: feat(core): editor logic

- `Projection.build(lines:tree:zoom:toggled:)`:
  - rows (summary, gap, code) with UTF-16 ranges and a source line per row;
  - `row(at:)`;
  - the requirement's rules: a node is open when its depth is below the zoom level; a click flips that; uncovered lines become a `⋯ N lines` gap row; runs of only blanks or brackets are dropped.
- `PseudoRanges.validate` (out of the file, overlapping a sibling, outside the parent) and `PseudoRanges.indentation` (the fallback).
- `Syntax.snap` with the container rule, plus `Syntax.highlights` mapping captures to token kinds, for Rust and Java.
- `LSPFrame`: Content-Length encode and decode, including a message split across reads.
- `DoneWhen`: the asserts in a named test function with their labels, and their ✓/✕/○ state given the panic line.
- Tests: one `@Test` per rule above, using fixtures from the prototype's real Claude output (PaymentService.java, pseudo.rs).

## PR 5: feat(app): workbench screen with the classic editor

- `Screen.workbench`, the sidebar entry and the debug hook.
- Workspace and editor:
  - the file tree from `workbench.files`;
  - `CodeEditor`, with the current line, bracket marks, auto-indent, Tab/⇧Tab, ⌘/, ⌘F and ⌘S;
  - `LineRuler`, with line numbers, ● on error lines and ▶ on test functions.
- Highlighting and LSP:
  - tree-sitter highlighting, with semantic tokens on top;
  - `LSPClient` for rust-analyzer only, with a guard so each server sees only its own language;
  - diagnostics, hover, definition.
- The run toolbar (⌘R, ⌘B) with the Output and Problems panels.
- `app-install.sh` copies the resource bundles.
- Check: open the unit1 demo crate, see the colours, an error underline and hover, ⌘-click across files, run green and red.

## PR 6: feat(app): pseudo view

- The zoom bar (⌘1–4) and its source label.
- The editor shows the projection when zoomed out and is read-only there.
- Clicks toggle a row. A double-click on a code row and go-to-definition both switch to Code.
- The gutter maps through the projection.
- An edit drops the summary; a save asks for a new one.
- Check: the Java and Rust files at each zoom, a cached reopen, and the fallback with the daemon's Claude stubbed to fail.

## PR 7: feat(app): manual unit loop

- The ladder list from `unit.list`:
  - green ✓, the current unit dotted, the rest numbered;
  - clicking a unit with a red check makes it current.
- The bar (NOT RUN / RED / GREEN with its glow), and the relief sound on the first red → green.
- Done when, from `DoneWhen`, and the card.
- Ask: `ClaudePanel` on the ticket's session with the tutor brief, the file, its diagnostics and the run tail, plus the four help buttons.
- Check: red → edit → green by hand on a seeded unit.

## PR 8: feat(daemon): automatic runs

- `auto.start {ticket, autoplay}`, `auto.stop`, `auto.status`. One run per ticket at a time, with its own ACP session key `auto:<ticket>`.
- The loop, per unit with a red check:
  1. Insert `test_code` if it is missing.
  2. Run the unit test and record `red_msg`.
  3. Prompt Claude with the unit, its card, its gate and the red output.
  4. Wait for the hub's turn-end event.
  5. Parse ROUTE/CHANGE into `steps` and `change`, then run the unit test again.
  6. After 3 tries still red, set `stopped`. When green, store `diff`, `secs` and `greened`.
  7. With Auto-play off, stop after each green.
- The permission policy, applied by the daemon only to `auto:` sessions and only inside the ticket's repo: see "Open for the user".
- Tests:
  - the loop runs against `acp/fake.rs` with an injected unit runner: red → green on try 2, and red three times → stopped;
  - Auto-play off stops after one green;
  - a permission request outside the policy is passed to the app, not answered.

## PR 9: feat(app): Automatic mode and Route

- The Manual/Automatic switch, Auto-play, Run/Stop, the status line, and `ClaudePanel` on `auto:<ticket>`.
- The editor reloads files changed on disk when the buffer has no unsaved edits.
- `UnitRouteView`, opened from the zoom bar and from "Route ↗": started red, ended green, tries and time, the steps, and Change with a pseudocode/diff toggle.
- Check: two units with Auto-play on, then a run with it off, and Route read after each.

## PR 10: feat: Shape

- Daemon: `shape.file {ticket}` takes the newest assistant turn's `TASK` block, writes the ticket's title and body, and replaces the ticket's units with the ladder.
  - With no block it errors, and the app asks Claude for one, then retries once.
- Tests: the parser, including Rejected on the lines below its label, a missing block, and a ladder line without `red:`.
- App: "＋ Shape" opens `ShapeView` (a chat on a new ticket with the Shape brief, and "File as task"). Once filed, the workbench loads the new units.
- Writing the red tests for filed units is not in this PR (see "Later").

## Later (not in this epic)

- Claude writes and verifies the red tests for a filed ladder: verify red, solve, verify green, then throw the solution away.
- The learner profile note.
- Green → review → commit.
- References, completion, rename, the outline, quick open, `rg` search, editor tabs.
- Language servers beyond rust-analyzer.
- Layer 1 as tools for automatic Claude.
  - The LSP lives in the app, so this needs either an app ↔ daemon bridge or the daemon running its own language servers. It is a design question of its own.

## Open for the user

1. **The automatic-mode permission policy.** I propose that the daemon allows `allow_once` for edits and Bash inside the ticket's repo, and passes anything else to the app.
   - In the prototype the app answered every request itself, preferring `allow_always`.
2. **Shipping.** Either one `feat/ladder-editor` branch with these ten commit groups, merged locally with `--no-ff` like the skins epic, or one PR per section on GitHub.
3. **Daemon vs app for automatic runs.** I chose the daemon (Decision 1). It is the bigger PR 8, but it removes the polling heuristic and survives closing the app.
