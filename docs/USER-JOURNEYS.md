# ADHDev user journeys (draft v1)

Target state: these journeys describe what ADHDev is working towards, and are the basis for agent-driven end-to-end runs once it gets there. Many won't pass today. The status markers and "Gap" lines record the distance from adhdev `main` @ 68ea903 (2026-12-14).

## How other sessions use this

- Before calling a change done, pick the journeys it touches (by ID: C1–C3, J1–J12) and run them as written.
- Report per journey: each step and each Check line as pass / fail / blocked by a listed Gap, with the snapshot or command output as evidence.
- A journey that fails on a step outside its Gap list is a regression; a Gap that now passes means the marker here should be updated.
- Edit the journeys only to fix them against what was decided with the user, not to make a failing run pass.

## The pieces

| Piece | What it is | Where |
|---|---|---|
| **Cockpit / ADHDev** | Former name "cockpit". Local hub: Rust daemon (`adhd`, 127.0.0.1:4747) holding tickets, projects, units, Claude ACP sessions, focus blocks; SwiftUI app on top. | `Projects/adhdev` |
| **Editor** | ADHDev's Code mode: vim layer, tree, LSP, focus lanes, pseudocode blur, provenance, spots, ladder column. | `app/Sources/ADHDev/Workbench*`, `CodeEditor.swift` |
| **Wishlang** | "Write the call you wish existed": save a call site, Claude writes mocked items below it, you adopt, then `implement`. Also `wishlang pseudo` (Java as pseudocode, zoom 0–2). | `Projects/Wishlang/wishlang` |
| **Waypoint** | A change (PR/ticket) as a review "case" on a canvas: bounties (questions), cards (evidence), strings (proves/contradicts), stamps, trail. Claude works it through MCP and never approves. | `Projects/Waypoint-mvp`; embed prototype in `adhdev-proto-waypoint` (uncommitted) |

## How an agent drives it

- App: `ADHDEV_HEADLESS=1`, `ADHDEV_KEYS` key feed (`#` = snapshot), `ADHDEV_SNAP`, `ADHDEV_SCREEN` / `ADHDEV_WB_*` to start mid-journey.
- Daemon: isolated, `ADHD_DB=<fixture.db> ADHD_TMUX_SOCKET=e2e adhd daemon run --port 4798`.
- Claude: `E2E_CLAUDE=fake|real`, default `fake`.
  - `fake`: the daemon's scripted ACP agent (`backend/src/acp/fake.rs`) plays Claude from a per-journey script. Deterministic, free, offline. Assertions may check exact text.
  - `real`: `claude-agent-acp` with the logged-in `claude`. Needed for thorough verification (Shape, auto-play, summaries, lanes notes, rewrites, wishlang cycle). Assertions check shape, not wording: "a TASK block was filed with ≥1 unit", "the summary is non-empty and covers lines 10–40".
  - Journeys that need Claude are tagged `[claude]`. Under `fake` they still run end to end.
- Assertions: snapshot + daemon state (`adhd tool …` / `/api/summary`) + git state of the fixture repo.
- Waypoint standalone: browser pane against `npm run dev` (5174).

Legend: ✅ on main · 🧪 prototype only · ⚠️ built but unverified · ❌ not built

---

# Core journeys (most common, run these first)

## C1 Explore, build, fix, commit (✅ up to commit, ❌ commit)
The everyday loop. Start: fixture repo with one failing test and one compiler warning, No task unit.
1. `␣o` → pick the repo folder. Unit is "No task", dim "exploring" band.
2. `-` tree → open files, `z1`/`z2` to skim them as pseudocode, `F` lanes to follow a call. `[claude]`
3. Poke at it: edit in vim, `:w`, undo.
4. ⌘B check → diagnostics in the gutter; `]d` walks them.
5. ⌘R unit test → the failing test shows red with its output.
6. Fix the code (`␣.` code action where offered), ⌘B and ⌘R again → green.
7. Tree shows M on changed files; changes gutter shows the hunks.
8. Commit action: one key opens a commit sheet listing the changed files with a message field. Pick the files, write (or accept a drafted) message, confirm → commit.
Check: build and test results match `cargo`/`mvn` run outside the app; the commit exists with only the picked files and the typed message; the tree's M marks clear.
Gap: ADHDev has no commit action yet (decided 2026-12-14 to add one; a terminal inside the editor stays rejected).

## C2 Understand what a colleague did (⚠️ partial)
Start: fixture repo with commits by a second author ("colleague") on top of yours.
1. Open the repo; tree marks files the colleague touched (M/A from git).
2. Changes gutter + blame on a file show their lines and commits.
3. `␣h` provenance → their lines vs yours.
4. `z2`/`z3` on their changed methods → pseudocode of what the change does. `[claude]`
5. Follow the change: `gr` references, `F` lanes from their entry point.
6. Optional: open their PR as a unit → Review mode, Waypoint case. 🧪
Check: every file and hunk the colleague changed is reachable from the app; none of yours shown as theirs.
Gaps: provenance only knows "claude vs you", not named people. Review's "Team" path is a stub. No "commits since X / by author" list.

## C3 Understand what Claude did after a prompt (⚠️ partial) `[claude]`
Start: unit with an ACP Claude session; you prompt it to implement something in the fixture repo.
1. Prompt from the Claude panel; approve or deny permission prompts as they come.
2. Session ends → Chat reader (Plan → Chat) shows the turns and the `asks`.
3. Tree marks the files Claude touched; changes gutter shows its hunks.
4. `␣h` provenance → Claude's lines vs yours.
5. Pseudocode zoom on the changed methods → what the change does, in steps.
6. Route (for ladder auto runs) → legs, steers and evidence.
7. Optional: Waypoint hooks captured the session → Journey acts/checkpoints in the case. 🧪
Check: every file Claude wrote is listed; provenance marks exactly Claude's lines; denied commands never ran.
Gaps: provenance detects Claude via commit authorship and the wish journal, so uncommitted Claude edits from a plain prompt may show as yours. Route exists only for ladder auto runs, not for an ad-hoc prompt.

---

# Feature journeys

## J1 Pick today's work (✅)
Start: fixture DB with synced Jira + GitHub items, no open unit.
1. Launch → Plan board shows "What do you want to work on?", open units, up next, synced items.
2. `adhd add "title" "body"` from a shell → ticket appears live (SSE).
3. Select a ticket → it becomes the unit; top bar shows unit chip, Plan mode, green "implementing" band.
4. "Start now" → Code mode.
Check: unit chip, role colour, daemon reports the ticket as the active unit.

## J2 Shape a ticket into a ladder (✅) `[claude]`
Start: unit with a vague ticket, Plan mode.
1. ＋ Shape → Claude planning chat; answer its questions.
2. Claude emits a TASK block → file it (`shape.file`).
3. ⌘L → ladder column lists ~25-min units with "done when" checks.
Check: `unit.*` in daemon matches the column; ticket body has actionable steps.

## J3 Work a unit by hand, red to green (✅)
Start: unit with a ladder, first unit red.
1. Code mode, select unit → card + red bar.
2. Edit with vim (`i`, type, `~e`, `:w`), ⌘R runs the unit test → still red.
3. Ask tutor → hint; ask again → help level escalates.
4. Fix, ⌘R → green bar; next unit becomes current.
Check: bar colour, unit state in daemon, file on disk.

## J4 Let Claude play a unit (✅) `[claude]`
Start: unit red, ladder in Automatic.
1. Tick Auto-play → Run.
2. Edit inside repo → allowed once without prompt; shell command outside repo → permission prompt in the app panel; deny it.
3. Fake agent fails 3 times → run stops, unit stays red.
4. Open Route → legs, steers and evidence of what Claude did.
Check: `auto.status` stopped after 3 tries; denied command never ran.

## J5 Read unfamiliar code as pseudocode (✅, ⚠️ real blur) `[claude]`
Start: Java file (`PaymentService.java`) open in Code mode.
1. `z1`…`z4` → File / Sections / Steps / Code; `zm`/`zr` step through.
2. `za` on a block → blurred to its summary and back.
3. Visual select + `zf` → own piece; `zd` drops it.
4. `ze` on a step → write new pseudocode → Claude's rewrite shown for review → apply.
5. Reopen file → summaries come from cache (no Claude call).
Check: snapshot per zoom; `piece.*` stored; rewrite applied only after accept.

## J6 Find your way around (✅)
Start: unit on a mid-size repo.
1. `-` tree → `/` filter → `↵` open; M/A marks on changed files.
2. `s` symbols, `p` relevant-only.
3. `F` focus lanes → cards from call hierarchy with Claude notes; `Tab` between cards and code.
4. `gr` references, ⌘-click definition, `]d` next diagnostic, `␣rn` rename.
5. `␣a` pin file, `⌃1` jump to it, `⌃Tab` recent files, `⌃o` back.
6. Minimap: related files starred, click jumps (mouse).
Check: caret/file after each jump; rename reflected on disk.

## J7 Wishlang cycle inside ADHDev (⚠️ real cycle never run) `[claude]`
Start: demo repo with `wish.toml`, `wishlang` on PATH.
1. Write a call to a method that doesn't exist, `:w`.
2. Cycle runs → mocked items appear below, tinted; hover shows why.
3. `␣w` a/g/p/y → all / hide generated / hide prototype / yours only.
4. `␣h` → provenance per line, claude vs you.
5. Adopt / accept a suggestion, `wishlang implement` → mocks replaced by real code.
Check: `wishlang items` / `decisions` agree with the screen; build green.

## J8 Switch between units without losing your place (✅)
Start: two units, each with file + caret + mode set.
1. Hold ⌥, Tab → switcher HUD, MRU first, tiles show "Last: code · file, line N".
2. Release on the other unit → its mode, file, caret, tree state restored.
3. Esc in HUD → stays put. Pick "No task" → dim "exploring" band.
Check: per-unit state restored exactly on round trip.

## J9 Review a PR with a Waypoint case (🧪 embed, ⚠️ data) `[claude]`
Start: PR unit linked to a Waypoint case, Waypoint server running.
1. Review mode → tree pinned with My path; canvas replaces tree area.
2. Bounties from unproven acceptance criteria in the left rail.
3. Claude (MCP) pins a code hunk and a run, strings it "proves" to a bounty.
4. Reviewer stamps PROVEN / SUSPICIOUS; Claude never sets approve.
5. ⌘-click a code card → Code mode at that path:line; the visit shows up in the case trail.
Check: case JSON in `data/cases/`; trail has the visit; no approval written by Claude.

## J10 A focus block, start to banner (✅)
Start: unit selected.
1. Plan → Focus (`gf`), `s` start block, `+` adjust.
2. Work (any of J3–J6).
3. Block ends → Review banner: shipped / found by Claude / not asked for, with evidence lines.
Check: banner counts match daemon `focus.review`.

## J11 Claude session in a terminal feeds the cockpit (✅)
Start: app open, `claude` session in a repo with the ADHDev hook.
1. Session runs `adhd claim KEY`, `adhd comment`, `adhd close --summary`.
2. App updates live: ticket state, comments, chat reader (Plan → Chat).
3. Leftover worktree → Home "Loose ends" card lists it.
Check: ticket closed with summary; Loose ends shows the path.

## J12 Waypoint on its own, in the browser (✅ app, ⚠️ fixture data)
1. Ledger → pick a change → change page → case file.
2. CommandField: search, Tab to ask, ⌘↵ run Claude.
3. Canvas: sticky, string (contradicts → red), frame, stamp, `0` fit, undo.
4. Hooks installed in a repo → a Claude session shows up as Journey acts/checkpoints.

---

## Out of scope
- IntelliJ plugin and the Zed fork.

## Not covered (yet)
- Claude / Team paths in Review (stubs).
- Vision items not on main: Explore/Edit modes, ⌘4, `T` tree, `N` notebook, clues/notes/questions in Review.
- Project search, ⌘P quick open.
