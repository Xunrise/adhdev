# Workflow: implementation plan

Built from `WORKFLOW-REQUIREMENTS.md` (prompt layer and daemon) and `WORKFLOW-UI-REQUIREMENTS.md` (app). The `proto/workflow` prototype is evidence only: its hook wording is kept, and its code is not.

## Interface between the daemon and the app

Every new field is optional, so old payloads still decode and the app behaves as it does today.

| Field / tool | Shape | Notes |
|---|---|---|
| `tickets.phase` | `proto\|spec\|plan\|build\|ship\|null` | null means no workflow; solo tickets keep today's behaviour |
| `tickets.ready` | bool | Claude sets it when it stops at a gate; a phase change clears it |
| `tickets.confirmed` | bool | set by Claude after "Feels right" in proto, so the app can tell Feels right from Write requirements; a phase change clears it |
| ticket JSON (`ticket.get`, board `Item`s, `/api/fights` bosses) | adds `phase`, `ready`, `confirmed`; bosses also get `pr` | |
| `ticket.update` | `{key, phase?, ready?, confirmed?, body?…}` | a forward phase move pays `PHASE_XP` = 60 (placeholder), at most once per ticket and phase (xp ref `phase:KEY:<to>`); null→proto pays nothing |
| `ticket.where {key}` | `{branch, worktree, ahead, merged, pr:{number,state}\|null, default, state}` | `state` ∈ `proto\|unshipped\|pr_open\|shipped\|leftover` |
| `project.set_ship` | `{project, ship_mode:"local"\|"pr"\|null, after_ship}` | |
| `project.list` rows | add `repo`, `repo_path`, `default_branch`, `ship_mode`, `after_ship` | |
| `project.loose_ends {project?}` | `{scanned, unmerged[], merged[], doing[]}` | rows: `{repo, repo_path, branch, worktree, ahead, dirty, age, key, project}`; doing rows: `{key, title, session, since}`; with no project it covers every project that has a repo |
| `project.clean {repo_path, branch, force}` | `{removed:{worktree, branch}}` | git refuses unmerged or dirty work unless `force`; the app sends `force` only after a confirm dialog naming the lost commits. "Doing, session ended" uses `ticket.update {status:"todo"}` |
| round `breakdown` | adds `clears`, `clear_xp` | display only; the xp ledger already holds the XP |
| session log | `{role:"phase", text:"plan>build", xp:60}` | written when the ticket has a live ACP session, for the Reader |

## Backend (`backend/src`)

1. **Migration v11** (`db.rs`): adds `tickets.phase`, `tickets.ready`, `tickets.confirmed`, `projects.ship_mode` and `projects.after_ship`.
   - `tickets.rs`: add `PHASES`; add the fields to `Ticket`, `COLS` and `from_row`; `update` validates the phase and logs a `phase` event (`plan → build`).
   - `projects::set_ship`.
2. **Phase clears**:
   - `score.rs`: `PHASE_XP` and a `clear` combo signal (`CLEAR_GAIN` 0.15, placeholder).
   - Move the body of `acp::emit` into `focus::signal_boss`, so `tickets::update` can signal a clear too.
   - `focus::finish_round` reports the clears in its breakdown.
   - `fights::list` returns `phase`, `ready`, `confirmed` and `pr`.
3. **Shared workflow prompt**:
   - `projects::of_repo` (one `COALESCE` query: home repo, else the project most of the repo's tickets belong to, else a project named like the repo).
   - `sessions::workflow_text(conn, exe, sid?, project, ticket?)`: the prototype's wording, plus:
     - phase, ready and confirmed are set through `ticket.update`;
     - the plan's steps are written into the ticket body as `- [ ]` lines and ticked during build (they become the boss's HP);
     - branches are named `proto/<key>-<slug>` and `feat/<key>-<slug>`;
     - the ship text depends on the project's mode and `after_ship`.
   - It replaces the old "belongs to project" paragraph.
   - `acp/mod.rs::prepare` and `view::system_prompt` append the same text for sessions the app starts.
4. **Where the work is**:
   - `ticket.where`, using `git` through `util::git`, with branches matched by the existing `key_in_branch`.
   - `gh pr view` runs only in `pr` mode, on demand. When the PR shows MERGED, the ticket closes and the boss is defeated and pays out, even after the round has ended. `fights::list` keeps a `phase=ship` boss on stage until then.
5. **Loose ends**: `project.loose_ends`, then `project.clean` (it checks `repo_path` is a known repo and refuses to touch the default branch).

## App (`app/Sources`)

1. **ADHDevCore model and logic**:
   - `Phase`, `Where`, `LooseEnds`; new optional fields on `TicketDetail`, `Item`, `Boss` and `ProjectInfo`.
   - New `Workflow.swift`:
     - `Gate` and its canned reply texts, word for word;
     - `gate(phase:ready:confirmed:state:)`;
     - `canSend(state:)`, which is false for terminal or desktop sessions, so the gate is read-only there (a click would otherwise start a second Claude through `ensure`);
     - `defeatUnlocked`, `fleeing`, `nextGates`;
     - `WhereState` with its tones.
   - `Rounds.estimate(clears:)` and `Tuning.phaseClearXP`.
2. **Wording**: new fields in both the neon and cozy tables. A missing field fails to compile.
3. **Boss forms**: `Cat.swift` and `Crab.swift` get one `switch phase`.
   - Crab: dashed outline, scroll, purple grid, today's crab, gold with a crown.
   - Cat: the same cat with a prop beside it (yarn, recipe card, mug, loaf, blanket and bow).
   - The mini boss shows only the colour, dash and crown.
4. **Task screen**: `PhaseStepper` (in `Components.swift`) and the where chip, in `TaskViews.swift`.
5. **Claude panel gate box**: above `replyRow`; ⌘⏎ presses it, and it sends through `fights.prompt`.
6. **Fight screen**:
   - phase in the boss tab, pips in `BattleDraw.hud`;
   - `PermissionStrip` becomes the gate strip, and a waiting permission request takes priority;
   - ⌘⏎ in the reply field presses the gate;
   - the slider is locked until Ship.
7. **Reader**: shows the `phase` log line.
8. **Prep**: lineup card shows the form, the phase and the next gate; the receipt gets a clears line; the Start line lists the next gates.
9. **Fleeing boss** in PR mode: faded, "Fleeing to CI · PR #N".
10. **Home**: a `LooseEndsCard` (new `LooseEnds.swift`); unmerged rows ask before cleaning up.
11. **Manage → Ship panel**: mode chips and the after-ship field, saved through `project.set_ship`.

## Tests

- **Backend** (`CARGO_TARGET_DIR=…/adhdev/target cargo test`):
  - v11 migration;
  - `of_repo` order;
  - phase move pays exactly once and clears ready/confirmed;
  - clears appear in the round receipt;
  - `workflow_text` snapshots for local mode with `after_ship` and for PR mode;
  - `session_start` context for a known repo with no ticket, a ticket with a project, and an unknown repo;
  - `ticket.where` and `loose_ends` against a temp repo with a worktree (unshipped, then merged → leftover);
  - `project.clean` refuses without force;
  - `pr` is null when there is no `gh`;
  - the ACP prompt carries the workflow.
- **App** (`swift test`):
  - `WorkflowTests` (every gate-table row, read-only solo, all where states, `nextGates`, `defeatUnlocked`);
  - clears are multiplied by the combo tier;
  - old and new payloads decode;
  - every phase and gate label exists in both skins;
  - `SkinLintTests` still passes.
- **End to end**:
  1. `./install.sh`.
  2. A fresh desktop session in a mapped repo proposes a ticket.
  3. Walk all five gates with the app's buttons, using `swift run ADHDev`, `ADHDEV_SCREEN` and `ADHDEV_SNAP` screenshots.
  4. Ship it merges and runs `after_ship`, then Loose ends is empty.
  5. Also check: a permission request takes the strip over a gate; a solo ticket's gate is read-only; both skins.

## Order and execution

- Delete the `proto/workflow` worktree and branch. Keep `docs/WORKFLOW-*.md` and move them to the new branch.
- New worktree `../adhdev-workflow` on branch `feat/workflow`, off an up-to-date main. All builds share one `CARGO_TARGET_DIR`.
- Two Sonnet implementers run in parallel:
  - backend: slices 1→5;
  - app: core slices 1–3, which do not need the backend.
- Then app slices 4–11 follow, in order, once backend slices 1–3 have landed.
- Atomic conventional commits, e.g. `feat(backend): …`, `feat(core): …`, `feat(app): …`.
- After it lands: slim the workflow section out of `~/.claude/CLAUDE.md`. I diff the two first, and you delete.

## Left out

- A background PR poller. Add it if merges must land while the app is closed for a long time.
- A `branch` column on tickets. Add it if branches without the ticket key turn out to be common.
- A "+60" pop on stage at a clear.
- Archiving desktop sessions.
