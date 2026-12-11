# ADH-4 Requirements: chat first, route on zoom-out

Prototype: `docs/design/chat-zoom.html` (confirmed). Earlier steps: `change-card-test.html`, `investigation-canvas.html`.

Goal: ADHDev replaces Claude Code for daily work. Starting work is as fast as typing. Focus blocks, separate threads of work and reward are encouraged, never enforced. Drift is captured, not punished.

## Chat (home)

- The app opens on a plain conversation and a composer. Starting work means typing. There is no ticket form and no empty canvas.
- The header shows:
  - the session title;
  - the route strip;
  - the focus timer;
  - a Route button.
- Route strip:
  - one dot per user message and one diamond per gate (Feels right, approvals, Ship it);
  - hovering an item shows its time and text;
  - clicking an item scrolls the chat to it and highlights it.
- Claude reports work as a change card:
  - a headline and at most 4 changes, in words the user sees in the app;
  - a status per change, for example Shipped, Not clicked through, Not asked for, or Found by Claude.
  - Clicking a row opens that change on the route.
- Claude suggests notes inline with "Pin it". Ignoring a suggestion has no consequence.

## Notes (post-its, not commitments)

- Notes hold what the user is after. There can be any number of them.
  - The user adds them with "+ Note", or Claude suggests them.
  - The title and lines are edited in place. Enter commits.
  - Emptying a line removes it. An emptied title reverts to its previous text.
- Rewording keeps the old title struck through underneath, as a trace and not a failure.
- A line can link to evidence:
  - ✓ means proven, ? means open, · means no evidence yet;
  - clicking the mark flies to the evidence;
  - there is no score and no progress bar.
- Pinning:
  - a pinned note gets a tack and "Pinned by you" or "Claude's idea, pinned by you";
  - red string runs from the tack to its evidence and follows the note when it is dragged;
  - Unpin reverses all of this.
- Claude's suggested notes are faded and dashed, with Pin and Dismiss. Dismiss removes the note.
- Put away fades a note and Bring back restores it. Nothing is deleted.
- Notes can be dragged anywhere on the canvas.
- The pinned rail shows pinned note titles only, in both chat and canvas. Clicking one flies to its note.

## Canvas (looking back, never deciding)

- The canvas is reached only by zooming out of the chat: ⌘↑, pinching out, the Route button, or a change-card row. The chat shrinks into the card being read.
- Card types:
  - You (purple): what the user said.
  - Claude legs: headline, a footprint glyph across App / Core / Tests / Daemon / Sessions / Database, a status, and tags such as Not asked for or Found by Claude.
  - Gates: black pills.
  - Evidence: ✓ ok, ! found, ? missing.
- Edge types:
  - route: ink;
  - branch or detour: purple;
  - not asked for: amber, dashed;
  - evidence: dotted.
- Text keeps one on-screen size at every zoom; only frames, positions and gaps follow the zoom. There is no zoom floor.
- Zoom out merges per box, never globally: card, turn box, phase box, session box.
  - A box that cannot hold its label (3 wrapped lines, longest word unbroken) merges with its neighbours into the next level; different branches can sit at different levels.
  - Labels: turn = the leg headline; phase = Claude's `so far:` line, else the phase name with a tag; session = the ticket title.
  - Phase colours (5, both skins), a shape per level, at least 28pt between boxes, and a phase-tinted route line through the gaps.
- Detail by room, not by zoom threshold: a box or card shows its headline, then as many change rows (status, tags) and ✓ evidence lines as fit, the rest as "+ n more". Boxes are as tall as their content.
- Click selects and expands in place, above its neighbours, at the current zoom (cards, turns, phases, session). Esc or a click on empty space collapses it.
- Double-click opens the chat at that turn (card or turn box) or zooms in until the box splits (phase, session). At close zoom a selected leg's checks sit right under it.
- Boxes, notes and text move rigidly with the canvas and leave the screen naturally; nothing is held at the viewport edge.
- Navigation: drag or scroll to pan; ⌃ or ⌘ scroll to zoom; +, −, Fit and 0 to fit.
- Back to the chat: ⌘↓, double-clicking a card, pinching in on a card, Open chat here, or the Chat button. The chat lands at that point, highlighted.
- The canvas has no composer and is not used to pick what to work on.

## Branching

- Branch from here opens a fresh chat that starts from that point.
  - Claude carries the route up to there as context.
  - Everything after that point stays on the canvas, untouched.
- In a branch chat, the route strip shows the earlier steps dimmed.
- New messages appear as dashed "New branch" cards off the branch point.
- Sending in the main chat extends the route from its end.

## Focus and review

- A focus timer sits in the header.
- When a block ends:
  - the chat zooms out and the route replays card by card;
  - then a banner shows the duration, what shipped, what Claude found, and the evidence gained by pinned notes;
  - the banner offers Take the break (5:00) and Back to chat.
- Not prototyped yet: Ship it, and coming back to a session, open the review at change-card altitude.

## Where the data comes from

- What changed comes from git. Subagents edit through Bash, so tool hooks miss their edits.
- What Claude read comes from transcripts.
- Delivery comes from worktree, merge, push and install events.
- Change-card headlines are compressed from Claude's summaries and commit subjects to at most 4 changes.

## Edge cases found

- Claude-found work (the live-run fix) and unrequested work (Blockers) must be distinguishable from what the user asked for.
- Missing evidence ("nobody clicked the new screens") is an open question, not a failure.
- A detour (Clean/Verbose) shows as a branch off the route and can have its own note.
- New branches must not overlap cards or notes. The prototype places them naively; a real version needs layout.
- A chat line that refers to a dismissed suggestion keeps its text and loses its button.
- Long headlines: the turn level must still appear, so labels wrap to 3 lines with an ellipsis; a word is never broken.
- Fit includes notes and boxes; without logged phases, gates stand in for phase changes.

## Rejected on the way

- A turn-by-turn graph of prompts and replies. The work is a sailboat: each steer responds to what Claude did so far.
- A map of where changes live on its own: it says where, not what.
- A map plus commit lines, and dense summaries: too much to read.
- Separate Session and Changes levels (redundant), and a detail view that expands everything.
- A fixed pinned objective with an "n of m proven" score: it reads as a commitment.
- An empty canvas as the starting point, or the canvas as a place to choose work.
- A composer on the canvas.
- Heavy metaphor vocabulary (wake, tell-tales, logbook).
- Text that scales with zoom (unreadable at both ends), and a single global zoom level for all boxes.
- Detail decided by a zoom threshold alone (it left big boxes empty); boxes or labels held at the viewport edge.

## Out of scope for now

- Waypoint's stamps and drawing tools.
- The "is" layer: environments, CI/CD and external APIs as a system map under the route.
- A cross-session overview beyond the far-zoom labels.
