# ADH-4 Plan: chat first, route on zoom-out

Requirements: `adh-4-requirements.md`. The prototype is evidence only: `chat-zoom.html` is not ported.

## Shape

Seven stages. Each stage works on its own and is shipped (merged into `main`, tests run, installed) before the next one starts. Work happens in one feature worktree per stage, off an up-to-date `main`: `feat/adh-4-<stage>`.

Pure logic lives in `ADHDevCore` and is unit-tested. Views stay thin, following the current split.

The daemon uses the existing seams:
- `TOOLS` entries;
- `MIGRATIONS` entries;
- `acp/view.rs` parsers;
- `ship.rs` and `util::git`.

Data still arrives by polling, as it does today. The live route lags by one poll interval, which is acceptable for this work.

## Decision with a default

**The game layer** consists of the boss stage, fights, Defeat/Flee, the XP top bar, Home, Prep and Rounds.

The default, unless you say otherwise:
- remove the boss stage and the fight wording from the chat path;
- show XP and level only in the end-of-block review, as the reward;
- leave Prep, Rounds and Quests untouched and file them as their own ticket.

## Stage 1: Chat screen (app)

Changed during the build: Stage 1 is additive. The old ADHDev (Home, New task sheet, battle screen) stays; the chat is a new `Screen.chat` with its own sidebar entry, and nothing is deleted.


- `Screen.home` becomes the chat:
  - The current session's thread comes from the existing `ThreadModel` and `Conversation`, and the Clean/Verbose pill stays.
  - A plain composer replaces the BottomBar fight controls. Enter sends; Stop stays, as `cancel`.
  - With no session open, typing calls the existing `task.start` and files the ticket silently.
- A slim sidebar lists sessions, most recent first. Home dashboard, `NewTaskSheet`, `nav.composing`, BattleScreen's three columns and the boss Stage are removed from the chat path.
- The header holds:
  - the title;
  - the route strip;
  - the focus timer (existing `FocusTimer`, click to start or end a block);
  - a Route button (disabled until Stage 5).
- Core `RouteStrip`:
  - builds strip items from turns: one dot per user turn, and a gate when a user turn matches the workflow gate phrases (Feels right, Approve…, Ship it).
  - Clicking an item scrolls the chat and highlights the turn.
- Tests:
  - `RouteStripTests`: dots, gates, briefings excluded, order.
  - `Conversation` tests stay green.

## Stage 2: Route data (daemon)

- Migration 13:
  - `acp_turns.head_before` and `head_after` store the git HEAD at turn start and end.
  - The `events` table gains kinds for ship evidence: merged, pushed, installed.
- Footprint (`route.rs`, new):
  - `git diff --name-only head_before..head_after`, plus uncommitted files at turn end, mapped to areas.
  - Areas are the repo's top-level folders, split one level further where a folder dominates, as in the footprint test.
  - No hard-coded App/Core lanes; the areas are generic per repo.
- Changes block:
  - The ACP system prompt (`view::system_prompt`) asks Claude to end a turn that changed something with a fenced `changes` block.
  - The block holds a headline, at most 4 `- change | status` lines, optional `checked:` evidence lines and optional `note:` suggestions.
  - `view::changes` parses it the way `offers` is parsed. A malformed or missing block means no card, never an error.
- Route builder (`route::build(key)`): a pure fold of turns, footprints, ship events and branches into nodes and edges.
  - Nodes: steer, leg, gate, evidence.
  - Edge kinds: route, branch, unasked, evidence.
  - A leg is unasked when its change status says so; it is Claude-found when evidence of kind `found` precedes it.
- Endpoint: `GET /api/acp/:key/route`.
- Tests:
  - parser cases: valid, missing, more than 4 lines, junk;
  - footprint on a temp git repo;
  - the route fold from fixture turns;
  - migration replay.

## Stage 3: Change cards in chat (app)

- A Core `ChangeCard` model decoded from the route's leg nodes.
- The chat renders a card where the block was: headline, rows with status, and Not asked for / Found by Claude tags. The raw block is hidden in Clean mode.
- Rows deep-link to the canvas, which goes live in Stage 5; until then they scroll to the turn.
- Tests: card capping and status mapping.

## Stage 4: Notes (daemon and app)

- Migration 14 adds a `notes` table:
  - id, key, title, lines (JSON: text plus optional evidence node id), was (JSON list), pinned, suggested, away, by, x, y, created.
- Tools:
  - `note.add`, `note.update`: rewording appends the old title to `was`; an emptied title is refused.
  - `note.pin`, `note.away`, `note.dismiss`: dismiss deletes, and only for suggestions.
  - `note.list`.
- `note:` lines from the changes block become suggested notes. Duplicates by title are ignored.
- App:
  - A pinned rail under the header shows titles only; clicking one flies to its note.
  - Inline "Pin it" rows in the chat.
  - A post-it view, editable in place, used on the canvas.
- Tests:
  - tool behaviour (was-history, dismiss rules);
  - Core `NoteEdit` (enter commits, empty line removes, empty title reverts).

## Stage 5: Canvas (app)

- Core `RouteLayout`, pure:
  - places nodes left to right by time;
  - lays out branches and unasked legs on their own rows;
  - keeps notes where the user dropped them;
  - avoids overlaps, which the prototype could not.
- Core `RouteGroups`: boxes card → turn → phase → session, each with a label (leg headline; `so far:` or phase name; ticket title) and a phase; `visible(layout:scale:)` decides per box whether its children hold their labels (3-line rule, longest word, 28pt gap), else it shows merged.
- Core `RouteDetail`: a pure fit of a box's or card's lines (headline, change rows, ✓ evidence, counts, turn headlines) to its room, with "+ n more"; box heights follow content.
- `ZoomLevel` only marks close (evidence cards, chat on pinch); no floor scale. Text is constant size; frames and positions follow the zoom.
- `RouteCanvas` view:
  - pan with scroll or drag, zoom with `MagnifyGesture` and ⌃/⌘ scroll, plus `+`, `−`, Fit (includes notes and boxes) and 0;
  - phase colours, a shape per level, phase-tinted route line, red strings ending at the nearest box border;
  - click expands a card or box in place (z-order, shadow); Esc or an empty click collapses; double-click opens the chat (turn) or zooms to split (phase, session);
  - no clamping to the viewport: everything moves rigidly with the canvas.
- Daemon: `so_far` on legs (`so far:` line) and phase events on route nodes.
- Transitions:
  - ⌘↑, pinch out, Route button or a change-card row: chat to canvas, with the chat scaling into the leg card through a matched geometry effect.
  - ⌘↓, double-click, pinch in on a card, or "Open chat here": back to the chat at that turn.
  - The `Swipe` monitor is gated off while the canvas is shown.
- Tests: layout (ordering, branch rows, no overlaps), per-branch levels, gaps and word rule, detail fit, phase colours.

## Stage 6: Branching (daemon and app)

- Migration 15: `acp_sessions.parent_key` and `parent_turn`.
- Tool `session.branch {key, turn}`:
  - creates a child ticket "Branch of KEY", in the same project and repo;
  - starts an ACP session with a briefing built from turns up to `turn`. `shown` says "Branched from …", so Clean mode stays clean.
  - The parent route shows the branch edge.
  - The branch gets its own worktree, so the folder rule found in ADH-2 holds.
- App:
  - "Branch from here" opens the child chat.
  - Its route strip shows the parent's steps up to the branch point, dimmed.
- Tests:
  - the fake agent records a seed that contains exactly turns ≤ N;
  - parent links;
  - the route shows the branch.

## Stage 7: End-of-block review

- Tool `focus.review {block}`, a digest over the block's window:
  - legs shipped, Claude-found legs, and evidence gained by pinned notes;
  - XP from the existing ledger.
- App:
  - When a block ends, zoom out to the canvas and replay the cards in time order. Reduced motion skips the animation.
  - Then a banner with "Take the break" (the existing `breakOffer`) and "Back to chat".
- Tests: the digest over fixture turns and events, and an empty block.

## Out of scope

- Ship-it and return-to-session review at change-card altitude: a follow-up once Stage 7 is in.
- The "is" layer, stamps, drawing tools, and a cross-session overview.
