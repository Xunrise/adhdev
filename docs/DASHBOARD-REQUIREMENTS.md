# Cockpit Dash: requirements

Derived from the SwiftUI prototype on branch `proto/dashboard` (`dash/`, plus daemon changes in `src/acp.rs`, `src/board.rs`, `src/http.rs`, `src/tools.rs`, `src/db.rs`), as confirmed in conversation on 2026-12-02. The prototype is evidence, not a starting point; see `DASHBOARD-HANDOVER.md` for how it was built and what it cut.

## Purpose

- One native place to see all work, focus on it, and get it done with Claude, built for someone with ADHD who loses time to context switching between apps.
- It must feel like a game: juicy feedback on every interaction, XP, levels, streaks, combos, boss fights. The fun is the point, not decoration.
- Single user, local only, macOS. A native SwiftUI app (macOS 14+) talking to the existing cockpit daemon over its localhost HTTP API. The daemon is the source of truth; the app holds no state of its own beyond per-view preferences.

## Data model

- Work is organised as **account (client) → project → item**. Accounts are customers (PSA, Allianz, eClever, SQUER, …); "Internal" holds cockpit tickets whose project has no account.
- Items come from **ingest streams**. Cockpit tickets are read live from the tickets table. External streams (first: the Notion "Secretary" commitments the user's Cowork job maintains) are upserted through one generic endpoint, keyed by `(source, ext_id)`, keeping the first `done_at`.
- Secretary mapping: Status Done → done; Waiting or Direction "Owed to me" → waiting; else todo. Account = the related Notion project's Client, project = its Name.
- An external item can be **mirrored** as a local ticket (pick the cockpit project/repo); item and ticket are linked both ways. While mirrored, the item shows the ticket's status (doing/done), the duplicate ticket row is hidden from lists, and finishing the ticket finishes the item. Mirroring is idempotent.
- Closing an item in the dashboard does not write back to Notion yet (open question).

## Navigation and screens

- Sidebar: HOME, FOCUS, NOW, PREP (via top bar), then one entry per client with open and overdue counts. "+ NEW TASK" at the bottom.
- Screen changes animate with one shared spring; the new view rises in while the old fades.
- Two-finger horizontal trackpad swipe goes back/forward through visited screens. Inside a fight it switches target instead.
- The top bar shows level + XP bar, day streak, done today, focus blocks today, a "PREP ROUND / ROUND ON" button, one card per running fight, and the pomodoro ring.

### HOME (landing page)

- Tiles: level ring (XP to next), streak (and best), XP today, XP/hour today, focus minutes today. Tiles are clickable: level/streak → History, the others → today's Day view.
- GitHub-style activity grid filling the width; clicking a past day opens its Day view.
- Charts: XP by hour today vs 14-day average; focus minutes over 14 days; XP over 30 days; a stacked overdue/open/waiting bar per client.
- Open project cards with a progress ring; clicking opens that client's list.
- Charts scrub on hover with a crosshair, a callout and a value-pitched tick.

### Lists (NOW and per client)

- NOW: Overdue, Due this week, Waiting on others. Per client: one section per project, open first, done (last 7 days) dimmed at the bottom.
- Rejected: a node-graph ("neuron map") as the main view. Lists and dashboards are the way.
- Each open row has a **one-click check** (see Juice), so several rows can be ticked off in a row. Clicking the title opens the task view.
- Completing shows an undo toast for 8 s (⌘Z); done rows have an undo on hover. Undo reverses the XP.

### Day and History

- Day view: XP, items done, focus minutes for that date, the hourly chart for that day vs the 14 days before, and a timeline of what happened (titles, times, XP). ‹ › step through days. Timeline entries open the task view.
- History: level, total XP, streak, and one row per active day with an XP bar; a row opens that day.

### Task view

- For cockpit tickets it covers the TUI's per-ticket features: editable title and description, status chips (backlog/todo/doing/done/canceled), priority chips, blocker, repo, linked context, the full event log as an activity feed, comments, close with an optional summary (via hold-release), reopen, start focus on it.
- A Claude panel shows the ticket's session over ACP: state, latest reply, recent tool calls, permission requests as buttons, a reply box, interrupt, and the way into a fight (new fight / join a running fight / enter its fight).
- For external items: status, due (red when overdue), open in source (Notion), mirror ("work on this") with a project picker, and once mirrored, the ticket's Claude panel.
- Rejected: the tmux terminal mirror and typing into tmux panes. Claude sessions are driven over ACP.

### New task

- A sheet with title, description (hint: `- [ ]` lines become objectives) and a searchable project picker. Creates a cockpit ticket and opens it.

## Claude sessions (ACP)

- The **daemon hosts Claude sessions** over the Agent Client Protocol by spawning `claude-agent-acp` (npm `@agentclientprotocol/claude-agent-acp`) per ticket, in the ticket's repo. Sessions keep running when the app quits or the user leaves a fight. Rejected: the app hosting sessions; tmux.
- Each session gets its ticket (key, title, description) appended to Claude's system prompt, and is told how to tag its replies:
  - `[[status]]` short progress line, `[[say]]` normal reply (default), `[[ask]]` question, `[[warn]]` heads-up, `[[error]]` failure/blocker.
  - Hook output quoted as `> **Warning:** …` counts as a warning, so plugin noise stays out of the conversation.
- The daemon folds the ACP stream into a per-session view: state (working / your turn / needs you / ended), streamed message, typed segments, latest status, recent tool calls with status, the pending permission request with its options, context tokens used, and a timestamped log (prompts, segments as they complete, tool calls and failures, permission asks and answers, turn ends).
- Context usage comes from the agent's usage updates when present, else from the last assistant message's token usage in the session transcript (`~/.claude/projects/*/<session>.jsonl`).
- Edge: a session started with a non-ticket prompt must still know its ticket (that is why the ticket goes in the system prompt, not only in the first message).

## Fights (focus mode as a boss battle)

- A **fight** groups bosses; a boss is a ticket. A boss is either a **Claude boss** (has an ACP session) or a **solo boss** (no session, for work like writing a mail).
- Every ticket in **doing** belongs to a fight; a doing ticket that is in none gets a solo fight of its own. Fights continue in the background and are shown as cards in the top bar (one mini crab per boss, HP and mana bars; red and glowing when a boss needs you). Several fights can run at once. Bosses from different projects/clients can be in the same fight.
- Joining a fight puts the ticket in doing. **Flee** asks where the ticket goes (canceled / todo / backlog) and stops its session. **Defeat** (hold-release) closes the ticket, stops the session, and removes the boss.
- Battle screen:
  - Bosses are the orange Claude Code crab as pixel art, each in its own lane. Look follows the session: working → legs scurry; needs you → red and shaking; your turn → calm orange; ended / solo → grey. Hits flash it white.
  - **HP** = the quest: unchecked `- [ ]` objectives in the ticket body (full until defeat when there are none). **Mana** (blue, amber < 30%, red < 15%) = free context window ("146k of 200k free"). Rejected: using context as the HP bar.
  - The targeted boss has a rotating reticle; click a boss, press Tab, or swipe to change target.
  - Claude's `say`/`ask` lines appear in a dialogue box (typewriter reveal with blips; live while streaming). A finished turn or a permission request is an **attack**: orb, screen shake. `status` lines show under the boss. `warn` → amber toast + small shake. `error` → hits the player: red screen-edge flash, big shake, red toast. Tool calls throw a "⚙ title" spark.
  - Non-targeted bosses that attack show a "!" bubble under them.
  - Permission requests turn into the move buttons (the agent's real options). While working: Interrupt.
  - Input: every keystroke pops with a spark and a tick; Shift+Enter inserts a line break (the field grows); Enter charges the message, then each letter flies at the target as a homing projectile, and the text is sent as an ACP prompt.
  - **Quest log** panel (toggle): target's key, priority, project, title, description with objectives as checkboxes, linked context.
  - **Combat log** panel (toggle): all bosses' logs merged by time, with icons per kind; filter ALL / selected target; text size A−/A+ (both remembered).
  - Esc leaves the fight (it keeps running), also while typing.
  - A pomodoro ring and, during a round, the combo meter sit top left.

## Pomodoro, rounds and XP

- Pomodoro widget (top bar popover and FOCUS page): glowing ring with a spark on its head, focus or break mode, presets 15/25/50 and ±5 before starting, −5/+5/Done/Abandon while running, the last ten seconds tick with pulse and haptics. Length and kind are stored per block.
- After a focus block completes, a break is offered: 5 minutes, 15 after every 4th block. Breaks earn no XP.
- **The loop: prep → round → summary → break (which is the prep for the next round).**
- **Prep screen**: pick bosses for the next round (any open task, grouped and searchable; Secretary items are mirrored on pick), invent goals on the spot (they become cockpit tickets in a chosen project), set Claude/solo per boss, pick the round length, see a live reward preview. Undefeated bosses of the last round are pre-filled. Starting the round puts the lineup into one fight and starts a focus block.
- **Quest giver**: a planning Claude agent in the prep screen (ACP session key `QUEST`, run in the chosen project's repo or home). It grooms work into round-sized units:
  - A **quest** is about one round (≈ 25 min) with 2–5 checkable subtasks. Accepting creates a ticket whose subtasks are its objectives; a quest prefixed with an existing key (`WIS-1: …`) grooms that ticket (subtasks appended) instead.
  - Work bigger than a round is an **adventure**: a chain of quests in order. Accepting creates a parent ticket (or grooms the keyed one) plus one ticket per quest, each blocked by the previous, appends the chain to the parent, and adds the first quest to the lineup.
  - It never changes code.
- **Round end**: the timer ends the round (abandoning ends it early). A summary card shows each line item and counts up the XP, lists what carries over, and offers "break & prep" (starts the break and opens prep with the break countdown).
- **Round XP** = (2 per focused minute + bounties) × average combo tier × sweep × completion + prep XP:
  - Bounty: 40 per defeated Claude boss, 25 per solo boss, ×1.25 for bosses that came with objectives (groomed work pays).
  - Sweep: 1 + 0.25 per boss when the whole lineup is defeated. Unfinished bosses only cost the sweep (chosen over a strict wager or bounties-only).
  - Completion: 1; an abandoned round pays 20%, nothing under 5 minutes.
  - Prep XP: 1 per active prep minute (max 10), 5 per accepted subtask, 10 per groomed ticket, 15 per chained quest; banked into the next round.
- **Combo** meter (0–2.2, decays with a 3-minute half-life; tiers ×1 < 0.5 ≤ ×1.5 < 1.0 ≤ ×2 < 1.6 ≤ ×3), fed by in-app signals only (system-wide idle time and frontmost app were offered and declined for now):
  - unblocking: replying to a waiting boss, worth more the faster;
  - steering: reply substance with diminishing returns; "ok"/"continue" barely counts, repeats count zero;
  - juggling: replying to one boss while another works;
  - reading: ~230 wpm of new Claude text credited while the app is frontmost, the battle visible, and the user recently moved, scrolled or typed;
  - outcomes: tool calls completing, defeats;
  - neglect: a boss waiting on the user for over two minutes drains the meter.
- Blocks fought as rounds earn round XP instead of the flat per-block XP. Closing an item still gives item XP.

## FOCUS page (pomodoro stats)

- The widget, plus tiles: minutes today, 7 days (with % vs the week before), focus streak (days with a finished block), completion rate, average finished block, breaks taken.
- Focus minutes per day over 30 days (finished vs abandoned), a weekday × hour heatmap, minutes per client, and the session list (actual vs planned minutes, outcome, task).

## Juice (applies everywhere)

- **Juice never delays an action.** The action runs on input; the juice plays on the result.
- Hover predicts, click anticipates, finish relieves:
  - hover: lift, glow in the element's colour, brightness, pointing cursor, soft tick and a light trackpad tick;
  - press: squish, low thunk, trackpad tap;
  - sidebar entries act on mouse-down, like native macOS sidebars; the selection highlight springs to the new entry, then a short pop, sparks and a chime;
  - other buttons charge while held and act the moment they are released, then pop, white flash, shockwave ring, sparks and a release chime (≈ 0.35 s);
  - non-navigating clicks released off the element: ripple from the cursor and a blip.
- Chart bars: hover → glowing outline in the client colour; press → the bar fills in 8 haptic steps (≈ 0.4 s); release on the bar opens the list, elsewhere drains the fill. Rejected: the circular pulse on bars.
- **One-click check** (list rows): hover shows a faint check; pressing completes at once, the check strokes in, pops, sparks and a level-change haptic play afterwards. A refusal un-checks it; the undo toast covers a wrong click.
- **Hold-release** (defeat a boss, close from the task view): pressing grabs; holding charges it over ≈ 0.8 s in steps that come faster as it fills (130 ms down to 40 ms), each a trackpad tick and a rising tick over a rising grind, while it squeezes and trembles harder. Full arms it: a breakaway clunk, a level-change haptic, "Release!", and it keeps trembling. Releasing while armed slams, thuds, bursts and shakes, and acts at once; releasing earlier drains it with a falling "nope".
- Rejected: the heavy slide-to-complete (static friction, resistance, the delay after the lock), the 160 ms wait between click and action, a swipe or a light slider in place of the check.
- Sound is synthesised in-app (no assets). Haptics on most clicks and drags (Force Touch: generic, alignment, level change).
- Level-up shows a full-screen banner; numbers roll; the XP bar springs.

## Known issue

- Transitions stutter slightly. Deferred by the user ("prototype; care about performance later"). The obvious redraw sources were already removed in the prototype; the clean build should profile with Instruments.
