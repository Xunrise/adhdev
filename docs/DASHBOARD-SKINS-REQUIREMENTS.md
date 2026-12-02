# Cockpit Dash: skins and the fight screen redesign

Derived from the Claude Design canvas "Cockpit Dash — Cozy" (pages v1–v3) and the SwiftUI prototype on branch `proto/cozy-skin`, as confirmed in conversation on 2026-12-02. The prototype is evidence, not a starting point. Extends `DASHBOARD-REQUIREMENTS.md`; where they conflict, this document wins for the fight and prep screens.

## Purpose

- A second skin, **Cozy**, next to today's **Neon** skin. Neon stays "space invaders, neuron activation". Cozy is pastel, lofi, coffee and blankets: a 25-minute chat with a cat instead of a boss fight. Much less intense, still alive.
- A redesigned fight screen and prep screen that both skins share. The skins differ in look, words, art, motion and sound, never in layout or functionality.

## Skins

- Neon is the default. The skin is a per-user preference, switchable from the top bar and remembered across launches.
- The skin only changes the dashboard app. The daemon, its API and its stored data keep their current names (`fights`, `rounds`, `xp`, …).
- Every colour, font and effect comes from the active skin. No screen may hard-code a neon colour, a white-on-black assumption or a monospaced font outside code and ticket keys.

### Cozy look

- Light mode. Palette: oat-milk background `#F6EFE4`, paper cards `#FBF7F0`, cocoa ink `#4A3B32`, blanket rules `#E3D6C3`, terracotta primary action `#C9785B`, dusk `#3B3046` for night elements. State colours: sage = working ("purring"), butter = your turn, rose = needs you ("wants you"), lavender = starting ("waking up"), grey = ended ("asleep").
- Type: New York (serif) for display, SF Rounded for body and labels, sentence case. Ticket keys and code stay monospaced. No ALL CAPS labels.
- Soft brown shadows and 16–24 pt corners instead of glows.
- Bosses are cats drawn in code (round body, ears, tail; closed happy eyes when content, open eyes and an ear twitch when it wants you, curled up with "z z" when its session ended). The mini crab in the top bar becomes a mini cat.
- The fight stage is a room: a dusk window with rain, a lamp with a slow breathing glow, a rug the cats sit on. The room is drawn inside the stage rectangle only and simplifies (no window or lamp) when the stage is a narrow strip.

### Cozy wording (UI only)

| Neon | Cozy |
|---|---|
| boss / crab | cat |
| fight, round | visit, tea break |
| ⚔ PREP THE ROUND / START ROUND | Who's coming over? / Put the kettle on |
| HP · objectives | tea · little things |
| mana / context | attention |
| XP, LEVEL | warmth, Cozy level |
| COMBAT LOG | Chat / Everyone |
| QUEST, quest giver | story, the wise old cat |
| DEFEAT (slider) · FLEE · INTERRUPT | Tuck in (pull the blanket) · Let it nap · Hush |
| NEEDS YOU · YOUR TURN · WORKING · STARTING · ENDED | wants you · your turn to talk · purring · waking up · asleep |
| COMBO ×N | purr streak ×N |
| break time | Stretch & refill |
| Pot sizes 15 / 25 / 50 min | a cup / a pot / an afternoon |

### Juice per skin

Both skins keep juice on every interaction; Cozy is slower and softer, never jumpy.

| Moment | Neon | Cozy |
|---|---|---|
| Typing | letters pop in at 130%, ammo counter, bar glow grows, tick with rising pitch | letters fade up, the target cat turns an ear toward you, quiet marimba tick |
| ⏎ send | letters fly one by one (today's `Tuning` gap, 35 ms) from the input to the target on an arc with a trail, rising pew | letters drift up like steam, wobbling (~1.2 s, 60 ms apart), one chime per word |
| Message lands | white flash, sparks, small decaying shake, "SENT" pop | slow blink, squash and stretch, 2–3 hearts, "+1 purr" |
| Boss replies | orb drops, bubble pops at 115%, typewriter at today's `Tuning` rate (55 chars/s) with blips | bubble grows from the cat (no overshoot), types at 40 chars/s, tail swish, "mrrp" |
| Needs you | boss turns red and jitters, one red edge flash, its tab pulses, two falling bells (repeat every 20 s) | cat sits up, ear twitch every 3 s, cushion glow breathes, tab glows rose, one wind chime (repeat at most every 45 s) |
| Defeat / tuck in | slider grinds, slams; three shockwave rings, 12 pt shake, XP counts up | slider pulls a knitted blanket over the cat; it curls up, "z z", warmth counts up, the lamp brightens; fabric swish, soft chord, purr |

- Cozy never shakes the screen, flashes red, fires sparks or plays the low "thunk" voice.

## Fight screen (both skins)

### Layout

- **Top bar:** focus timer, combo meter, one tab per boss (key + state; the one that needs you pulses; click selects, Tab cycles), Leave (Esc, the fight keeps running).
- **Body, three columns, nothing floats over the stage:**
  - Left (~260 pt): target ticket title, description clamped to 3 lines, "full ticket ⌘I" (opens the Ticket tab), objectives checklist.
  - Centre: the stage. Bosses never get clipped at its edges at any window size the app allows.
  - Right (~440 pt): the Reader.
- **Bottom bar, full width (the "attack on Enter" bar is kept):** target chip, the input (⏎ fires, ⇧⏎ new line), Interrupt, Flee / Let it nap, the defeat / tuck-in slider, a one-line keyboard hint row.
- **Permission strip:** when the target asks for a permission, a strip slides in above the bottom bar with the request and Allow / Always / Deny (y / a / n).
- **Per-boss HUD:** by default only the key and the state pill. HP bar, context bar and the status or title line fade in (~150 ms) while the mouse hovers that boss.

### Long replies and history: one Reader

- The stage bubble is a **teaser**: at most 3 lines of the latest reply, anchored under its boss, with badges (N questions, word count, has code) and "⎵ read all".
- The **Reader** panel has three tabs and replaces the separate quest and combat log panels:
  - **Thread** (target): the full conversation. Your messages right, Claude's left. Rendered markdown (headings, bullets, inline code); code and diffs monospaced in a box, folded after ~7 lines with "show N more lines"; each run of tool calls folded into one "N tool calls" line; sentences ending in "?" collected into an "asks you" box at the end of the message; a "↓ latest" control that never covers text.
  - **Ticket** (target): full description, acceptance criteria, objectives, links.
  - **All**: today's combat log for every boss, filterable to the target.
- **Reading mode** (⎵ with an empty input, ⤢, or clicking the teaser; ⎵ or Esc returns): the left column hides, the stage becomes a ~220 pt strip on the left with the bosses stacked vertically and still animating, the Reader takes the rest of the width with a history list (~250 pt, grouped by day and round, newest first, markdown stripped from snippets, "N ?" markers) and the selected message as an article (max ~680 pt). The top bar and bottom bar keep working.
- Each extracted question has **Answer**: it pins "↳ answering N · <question>" above the input and the sent message refers to that question.
- Search within the thread (⌘F), Copy, and "quote into the bar" on each message.

## Prep screen (both skins)

Agreed on the canvas (v2, v3); not prototyped in the app.

- Header: title, prep XP so far and active prep minutes, break countdown when a break is on.
- Step strip: 1 Pick → 2 Line up → 3 Start.
- **Pick** column: search (`/`), a chip per project plus "late only", items grouped by account and project, keyboard picking (↑↓, ⏎ adds). External (Secretary) items say up front that picking mirrors them into the project.
- **Line up** column: reorderable cards (drag) showing Claude or solo, the objectives ×1.25 toggle, the bounty and remove; "invent a goal" with a project picker; the quest giver lives here and its accepted quests and adventures land in the lineup.
- **Round** column: length presets (15/25/50) and ±5, an XP estimate laid out as a receipt (base, bounties, objectives, prep, sweep; totals at combo ×1 and ×3), and a pinned Start button (⌘⏎) that says what it will start and, when disabled, why.
- **Quick Look**: double-click or ⎵ on any item opens a detail overlay with the full ticket (description, context, acceptance criteria, comments collapsed), a summary of the last Claude session on it, objectives with checkboxes for which to bring into the round, links, "ask the quest giver to split it", "open in tracker", and ⏎ to add to the lineup. ↑↓ steps through the list while it is open, Esc closes.

## Other screens

- Home, Day, Focus, Charts, Lists and Task view take the active skin's palette, type and wording. Their layout is unchanged by this work. (Prototype only recoloured them; the v1 canvas shows the cozy intent.)

## Edge cases surfaced while iterating

- A boss swaying near the stage edge was clipped on the narrow centre stage; boss positions must stay inside the stage.
- The letter volley starts at the bottom of the stage in the prototype because the input sits outside the stage canvas; it should start at the input field.
- Pale cozy HUD text (rose, lavender) on the beige floor is low contrast; all text meets 4.5:1.
- The daemon's session log may split one streamed reply into many `say` entries; the Thread shows one message per turn.
- The cozy room must not sit behind panels or bars, and no cat may sit in front of the window.

## Rejected on the way

- Reader as a full overlay over the stage (hides the fight and needs-you signals, needs a second input).
- Reading mode as a top band with the reader below the stage.
- Panels floating over the stage; a dialogue box in the middle of the stage.
- Separate quest and combat log panels next to a transcript (duplicate history).
- HP and context bars always visible on every boss.
- The organisation's design system (dark, azure) for the cozy skin.

## Not verified in the prototype

- Live mouse hover, the Answer flow, the permission buttons, Tab and ⌘I were not clicked; the thread, ticket and history were fake data from a stand-in daemon.

## Decided in planning

- Full ticket text and comments come from the existing `ticket.get` tool; the last-session summary is the start of the newest stored turn plus the last close note (no LLM summary).
- The daemon keeps session history only in memory today; a new `acp_turns` table stores every turn from now on. History starts when that ships.
- Switching skin applies live.
- The Neon player ship stays, at the bottom of the stage; letters launch from the input past it.
