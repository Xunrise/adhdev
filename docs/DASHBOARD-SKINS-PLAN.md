# Cockpit Dash skins: implementation plan

Implements `DASHBOARD-SKINS-REQUIREMENTS.md`. The prototype on `proto/cozy-skin` is evidence only. It confirmed three things: the Reader's thread, markdown and question rules work; cats drawn in code work; and a cozy filter in `Sound.add` works. None of its code is carried over, including its global `Ink` statics, its sed-replaced literals and its harness.

## Decisions

1. **The skin switch is live.**
   - The skin is a field on the existing `Prefs` (DashCore, added by the settings screen in PR #4) and is chosen in the Settings screen as well as by the top-bar toggle. The app root passes it down as `.environment(\.skin, Skin.of(id))`.
   - Canvases receive the skin as a parameter on every frame.
   - `Sound.skin` is set in `.onChange(of: id, initial: true)`.
   - Cost: animations that are already running finish with the old skin's motion values.
2. **History comes from a new daemon table, `acp_turns`, with one row per turn.**
   - The reply is stored raw, with tool positions as offsets.
   - Why not today's log: it lives only in memory (`LOG_CAP` 200, `LOG_SHOWN` 60). It is lost when the daemon restarts, and it trims whitespace and blank lines, which breaks code and paragraphs.
   - Rejected: parsing Claude's private transcript files.
   - Consequence: history starts on the day this ships.
3. **The "All" tab** is today's `CombatLog.merge` over the live logs. It is empty after a daemon restart. The Thread tab is the durable history.
4. **The last-session summary** in Quick Look is the stripped first 3 lines of the newest stored turn, plus the ticket's last `closed` note. There is no LLM summary.
5. **Full ticket text, links and comments** come from the existing `ticket.get` (comments are events with `kind == "comment"`). Acceptance criteria render as part of the body's markdown. External items have no body, so Quick Look shows their title, due date, URL and "picking mirrors it".
6. **Objectives ticked in Quick Look** are stored on `RoundStore.Slot.focus: [String]`.
   - They reach Claude through a new optional `focus` argument on `fight.join`, which is appended to the seed prompt.
   - They are not scored; the ×1.25 rule is unchanged.
7. **Neon timings stay as pinned in `Tuning`:** reveal at 55 chars/s, letter gap 35 ms.
8. **One boss-art seam, written as a `switch`.** `BossArt.draw(&ctx, skin:, …)` and `MiniBoss` (renamed from `MiniCrab`) pick `CrabArt` or `CatArt`.
9. **Markdown: a small block parser in DashCore**, so it can be tested and folded.
   - It handles headings, paragraphs, bullets, numbered lists, fenced code (diffs detected by `+`, `-` and `@@`), quotes and tool runs.
   - Inline styling uses `AttributedString(markdown:, .inlineOnlyPreservingWhitespace)`.
10. **Letters, sparks and pops leave the stage Canvas.**
    - They draw on a full-screen effects overlay in a `"fight"` coordinate space.
    - The overlay is mounted only while `battle.fxCount > 0`.
    - So letters start at the input and cross column boundaries without being clipped.
11. **The Neon player ship stays.** It sits at the bottom of the stage, and letters launch from the input past it.
12. **Visual checks use a DEBUG-only snapshot hook.**
    - The env var `COCKPIT_SNAP=<png>` writes the window via `cacheDisplay`; `COCKPIT_SCREEN` jumps to a screen. Both exist in debug builds only.
    - `screencapture` lacks the screen-recording permission on this machine.

## Gates (every PR)

- **Rust:** `cargo test`, `cargo clippy -- -D warnings`, `cargo fmt --check`. The tmux locale caveat from `DASHBOARD-PLAN.md` still applies.
- **App:** `swift build` and `swift test` in `dash/`.
- **No `xctrace`/Instruments** without asking first.
- **Commits:** atomic, `type(scope): summary`.

Order: PR 1 and PR 2 can run in parallel. Then PR 3, then PR 4 (needs PR 1), then PR 5, PR 6 and PR 7.

## PR 1: `feat(acp): store turns and serve a session's thread` (daemon)

**`src/db.rs`, migration v8:**

```sql
CREATE TABLE acp_turns(id INTEGER PRIMARY KEY, key TEXT NOT NULL, session TEXT, kind TEXT NOT NULL DEFAULT 'user',
  started TEXT NOT NULL, ended TEXT NOT NULL, prompt TEXT NOT NULL, reply TEXT NOT NULL,
  tools TEXT NOT NULL DEFAULT '[]', stop_reason TEXT, error TEXT);
CREATE INDEX acp_turns_key ON acp_turns(key, id);
```

`kind` is `seed` or `user`.

**`src/acp/view.rs`** (stays pure):
- `Tool` gets an `offset` field.
- `tools` is no longer drained in `update`; the 8-item cap moves into `json()`.
- `begin_turn(text, seed, at)` records the turn start.
- New `turn_record(ended) -> Option<TurnRecord>` returns the raw message, the turn's tools with offsets, `stop_reason` and `error`.

**`src/acp/mod.rs`:**
- After `end_turn`, `persist_turn()` inserts the turn outside the lock and logs failures, the same way as `persist_ended`.
- New `Hub::thread(conn, key, before, limit)` returns turns newest first. `limit` defaults to 50 and is capped at 200.
- Each turn is annotated with the round it fell in.

**`src/http.rs`:** new route `GET /api/acp/:key/thread?before=&limit=`. It returns `{"turns":[…], "more":bool}`.

**`src/tools.rs` and `src/acp/fights.rs`:** `fight.join` takes an optional `focus: [String]`, which is appended to the seed.

**Tests:**
- view tests:
  - a turn record keeps blank lines and indentation;
  - offsets split the text;
  - the seed kind is recorded;
  - the JSON tool cap is 8.
- HTTP tests with the fake agent:
  - a turn is stored and served newest first;
  - the thread pages with `before`;
  - the thread survives a hub rebuild;
  - a turn names the round it fell in;
  - an agent that exits mid-turn stores the partial reply and the error;
  - `focus` reaches the seed.
- A captured response saved as `dash/Tests/DashCoreTests/Fixtures/thread-sample.json`.

## PR 2: `refactor(dash): skin seam with Neon tokens`

Goal: no colour, font, radius or glow literal is left in the views, and Neon stays unchanged. Cozy is not selectable yet.

**`DashCore/Skin.swift`:**
- `SkinID { neon, cozy }`.
- `Motion`: the per-skin juice numbers, with Neon built from `Tuning`.
- `CozyHex`.
- `Contrast.ratio` (WCAG).

**`CockpitDash/Skin.swift`:**
- `struct Skin`:
  - `id`, `ink: Ink`, `motion`, `colorScheme`;
  - `font(role, size, weight)`;
  - `r(radius)`;
  - `tone(pill) -> (fill, text)`;
  - `account(_)`.
- `@Entry var skin` on `EnvironmentValues`.
- A `glow(_:_:)` view modifier: Neon keeps today's shadow, Cozy gets a soft brown one.
- `Palette.swift` and `Neon` are deleted, and `Color(hex:)` moves into this file.

**Ink tokens.** The Neon value is the exact old expression. The Cozy value is filled in PR 6.

| Token | Neon | Cozy |
|---|---|---|
| bg | `Neon.bg` | `#F6EFE4` |
| stage | `Color(red: 0.01, green: 0.01, blue: 0.04)` | `#EFE5D6` |
| ink | `.white` | `#4A3B32` |
| shade | `.black` | `#FBF7F0` |
| primary | `.cyan` | `#A65A3F` (text-safe; `#C9785B` for fills) |
| good | `.green` | `#4F6E4A` |
| xp | `.purple` | `#7B6A9E` |
| hp | `.pink` | `#B5636E` |
| danger | `Neon.red` | `#A94F5A` |
| warn | `Neon.amber` | `#8A6A1C` |
| boss | `CrabArt.orange` | `#B0643F` |
| heat | `.orange` | `#B0643F` |
| gold | `.yellow` | `#8A6A1C` |
| rest | `Neon.rest` | `#5E7F5A` |
| muted | `.gray` | `#7A6D63` |
| ash | `Color(white: 0.5)` | `#9A8C80` |
| eye | `Color(white: 0.06)` | `#2E241F` |
| mana | `Color(red: 0.35, green: 0.6, blue: 1)` | `#5B7FA8` |
| fallback | `Neon.fallback` | `#8E7DB3` |

Two Neon greys change slightly, and this is accepted: `Color(white: 0.55)` in the combat log tone and `Color(white: 0.4)` in the empty mana bar both become `ash`.

**DashCore enums become semantic.** This removes the ambiguity of colour names:
- `BossLook.Pill` becomes `.working, .starting, .turn, .needs, .off`.
- `CombatLog.Tone` and `ComboGauge.Tint` get matching semantic cases.
- Tests are updated to match.

**Font roles:**
- monospaced, size ≥ 18 → `.numeral` (Cozy: serif);
- monospaced, showing a key or code → `.code` (monospaced in both skins);
- other monospaced → `.label` (Cozy: rounded);
- not monospaced, size ≥ 17 → `.title` (Cozy: New York);
- everything else → `.body` (Cozy: rounded).

**Migration.** One commit per screen group: shell/components, lists/task, home/day/charts/focus, battle, prep/rounds.
1. Each view reads `@Environment(\.skin)`.
2. Literals become tokens.
3. `.shadow` becomes `.glow`.
4. `cornerRadius: N` becomes `skin.r(N)`.
5. Default `Color = .cyan` parameters become `Color? = nil`, resolved in `body`.
6. Canvases get the skin as a parameter.
7. `preferredColorScheme(.dark)` becomes `skin.colorScheme`.

**Checks:**
- `SkinLintTests` scans `Sources/CockpitDash` (except `Skin.swift`) and fails on any of:
  - `Color(red:` or `Color(white:`;
  - `Color.white`, `Color.black` or `Color.cyan`;
  - bare `.cyan`, `.green`, `.purple`, `.pink`, `.orange`, `.yellow` or `.gray`;
  - `design: .monospaced`;
  - `Neon.`;
  - `CrabArt.orange`;
  - `preferredColorScheme(.dark)`.
- Before and after snapshots, using the DEBUG hook, of Home, Day, History, Focus, Lists, Task, Battle and Prep at 1280×800 against a DB copy on port 4748, compared side by side.

## PR 3: `refactor(dash): wording table and skin-cased labels`

**`DashCore/Wording.swift`:**
- One `let` per game phrase (about 60), with closures for parameterised phrases.
- `static let neon` and `static let cozy` must each set every field, so a missing phrase fails to compile.
- `state(SessionState)` replaces `BossLook.label`.
- `RoundSummary.lines` takes a `Wording` (default `.neon`), so existing tests pass.
- `ComboGauge.label` stays; the "combo" / "purr streak" prefix comes from `Wording`.

**Case handling:**
- ALL CAPS literals are rewritten in sentence case and get `.textCase(skin.caps)`: upper in Neon, unchanged in Cozy. `Chip` and `NavButton` apply this internally.
- Canvas text uses `skin.cased(_:)`.

**What gets cozy wording:** only game vocabulary (boss, fight, round, quest, XP, level, combo, defeat, flee, HP, mana, combat, bounty, sweep, adventure, sent, prep, break) plus the state labels. The cozy wording is taken from the requirements, and the rest is written in the same voice. The full Neon → Cozy table goes in the PR description for review.

**Tests:**
- No Cozy string contains an ALL CAPS word, ticket keys aside.
- Every state has a label in both skins.

## PR 4: `feat(dash): thread, markdown and stage layout in DashCore`

Pure logic with tests.

- **`API.thread(key, before:, limit:)`:** a 404 from an older daemon gives an empty page.
- **Models:**
  - `SessionView.message` is decoded;
  - `ToolCall.offset`;
  - new `Turn` and `ThreadPage` types.
- **`Thread.swift`:**
  - Reply tags are split while keeping whitespace. `[[status]]` segments are dropped; `[[ask]]` segments are kept and marked.
  - `Thread.message(from: Turn)`:
    - the seed turn's prompt becomes a "ticket briefing";
    - tool offsets split the reply;
    - consecutive tools fold into one `.tools(n, titles)` block.
  - `Thread.assemble(stored:live:)`, oldest first: the live turn is appended only while working or needing you, so a finished turn is never duplicated.
  - `ThreadHistory.groups`: by local day and round, newest first.
  - `Answering.compose`: `"> question\n\nreply"`.
  - `Quote.insert`.
- **`Markdown.swift`:**
  - `MD.blocks`;
  - `MD.questions`: "?" sentences in paragraphs and bullets only, plus `[[ask]]` segments, de-duplicated;
  - `MD.plain` for snippets and the teaser;
  - `MD.badges`;
  - `Tuning.Battle.codeFoldLines = 7`.
- **`StageLayout.swift`:**
  - Two modes: a row, or a strip when the stage is 220 pt wide or less.
  - Slots with a centre, a scale and a sway; sway is clamped so a boss footprint never leaves the stage.
  - `window(size:mode:)` is nil in strip mode, and no cat overlaps the window.
  - Footprint constants live in `Tuning.Stage`.
- **`FightKeys.swift`:**
  - y / a / n map to permission options.
  - `EscapeLayer.next` orders Esc presses: close search, then clear the answer pin, then exit reading mode, then leave.

**Tests:**
- `ThreadTests`:
  - streamed `say` chunks become one message;
  - tags are stripped;
  - tool runs fold;
  - the seed folds;
  - the live turn rule;
  - grouping;
  - the fixture decodes.
- `MarkdownTests`:
  - each block kind;
  - code is never trimmed;
  - diffs are detected;
  - folding at 7 lines;
  - no questions from code or headings;
  - `plain`.
- `StageLayoutTests`:
  - over widths 300–2400, heights 400–1300, 1–6 bosses and a full sway period, every footprint stays inside the stage;
  - strip slots don't overlap and are centred;
  - no cat overlaps the window;
  - at the minimum window, 1100×720, the stage is about 360×500 with room for 1–5 bosses.
- `FightKeysTests`.
- `TuningTests`.

## PR 5: `feat(dash): fight screen with the Reader` (Neon)

**Shell (`BattleScreen.swift`):**
- Layout: `VStack { BattleTopBar; HStack { BattleSide 260; StageView; Reader 440 }; PermissionStrip?; BottomBar }`.
- In reading mode, `BattleSide` hides, the stage becomes 220 pt wide and the Reader takes the rest.
- It owns the reading mode, answering, focus and Reader tab state (the tab via `@AppStorage`).
- It sets the `"fight"` coordinate space and the `FXOverlay`, and it routes the keyboard.

**New views:**
- **`BattleTopBar`:** the focus dock, the combo meter, boss tabs (key and state pill, pulsing while it needs you, click to select) and Leave.
- **`BattleSide`:** the title, a 3-line plain description, "full ticket ⌘I", and the objectives checklist (reusing `QuestBody`).
- **`Stage.swift`:**
  - `StageView`: background, boss Canvas and teaser. It reports its frame and the hover point. Picking uses `StageLayout`.
  - `StageBackground` at 15 fps, inside the stage only.
  - `Teaser`: 3 lines, badges and "⎵ read all". It is hidden in strip mode, and clicking it toggles reading mode.
  - `FXOverlay`: letters, sparks and pops in fight coordinates.
- **`BattleDraw`:**
  - draws bosses, HUD, reticle, orb, clamped bubbles and defeat, plus the Neon ship at the bottom of the stage;
  - the HUD shows only the key and pill until hovered, then fades in the bars and status line (`Tuning.Battle.hudFade = 0.15`).
- **`Battle`:**
  - stores the stage origin, the input frame, the hover state, an observed `fxCount` and the last typing time;
  - letters are laid out from the input frame;
  - goals are boss positions plus the stage origin;
  - a needs-you reminder replays the sound every `motion.needsRepeat` (20 s in Neon);
  - the edge flash also fires on entering "needs you" (Neon).
- **`BottomBar`** (replaces `BattleInput`):
  - target chip, input, Interrupt, Flee, slider and hint row;
  - a Neon ammo count;
  - the "↳ answering N · question" pin with ✕.
- **`PermissionStrip`:** the title and Allow / Always / Deny, marked y / a / n.
- **`Reader.swift`:** Thread, Ticket and All tabs.
  - Thread: a `LazyVStack` of messages, ⌘F search, and "↓ latest" as a capsule in the header row.
  - Ticket: body, objectives, links and collapsed comments.
  - All: the moved combat log content.
- **`ReaderMessage.swift`:** `MessageView` (Copy, Quote, Answer), `MarkdownView`, `CodeBox` (folding, coloured diff lines) and `AsksBox`.
- **`ReadingMode.swift`:** the history list (250 pt, grouped, "N ?" markers) and the article (max 680 pt).

**Data:**
- `FightStore.thread(key)` loads on demand.
- It reloads on an attack event for that key, when the session ends, and when the target changes. There is no polling.
- `loadOlder()` pages back.
- Messages and blocks are built once per change, never in `body`.

**Keyboard:**

| Key | Action |
|---|---|
| ⎵ | Toggle reading mode when the input is empty |
| Esc | The `EscapeLayer` order; typed text is never cleared |
| Tab / ⇧Tab | Cycle the target |
| ⌘I | Open the Ticket tab |
| ⌘F | Open the Thread tab and focus search |
| y / a / n | Answer a permission, only when the input is empty and the target needs you |
| ⏎ | Fire; with the answer pin set, send `Answering.compose` and clear the pin |
| ⇧⏎ | New line |

**Manual check** on a DB copy at 1100×720 and full screen. This covers what the prototype never verified:
- hover HUD;
- the Answer flow;
- y / a / n;
- Tab, ⌘I and ⌘F;
- Esc layering;
- letters flying from the input;
- strip mode with 5 bosses: nothing clipped.

## PR 6: `feat(dash): cozy skin`

Commits: palette/type/shapes, switcher, cat and room, motion and juice, sound and haptics.

**Palette, type and shapes:**
- `Skin.cozy` gets its token values.
- `tone()` gives fill and text pairs; text is darkened until it reaches 4.5:1.
- Serif for `.title` and `.numeral`; rounded for `.label` and `.body`.
- Radius map: 8→16, 10→18, 12–14→20, 16→24.
- A brown glow, and light mode.

**Switcher:** a ☾ / ☕ toggle in the top bar and a Skin picker in the Settings screen, both writing `Prefs.skin`.

**Cat (`Cat.swift`):**
- Happy closed eyes while working or on your turn.
- Open eyes and an ear twitch every 3 s while it needs you.
- Lavender and blinking while starting.
- Curled up with "z z" when ended or solo.
- The ear turns toward you for 1 s after you type.
- Squash and stretch when a message lands.

**Room (`Room.swift`):**
- A dusk window with rain, a breathing lamp that brightens after a tuck-in, and a rug.
- No window or lamp in strip mode.

**Motion and juice (`Tuning.Cozy`):**
- Reveal 40 chars/s; letter gap 60 ms; flight 1.2 s; letters drift like steam.
- No letter pop, no bubble overshoot, no shake, no sparks, no edge flash.
- Hearts when a message lands; the needs-you sound repeats every 45 s.
- Softer hover and press.
- Defeat becomes the blanket, the curl-up, warmth counting up and the lamp brightening.

**Sound and haptics:**
- `Sound.skin`; Cozy drops the thunk voice. Builds on the per-sound volume control from PR #4; the new cozy voices respect it.
- New voices: glide ("mrrp"), purr and swish.
- Cozy versions of type, volley (one chime per word), attack, needs-you, victory, slam/grab/drag and hover/click.
- The thud haptic becomes the align haptic in Cozy.

**Tests:**
- Contrast of ink, primary, good, warn, danger, hp, xp and every tone's text against oat and paper is at least 4.5:1.
- `Tuning.Cozy`.
- `SkinLintTests` still passes.

**Manual check:**
- switch skins mid-fight;
- all 7 screens in Cozy;
- every juice moment in the requirements table.

## PR 7: `feat(dash): prep v2 and Quick Look`

**DashCore `Prep.swift`:**
- `PrepPick.groups(board:query:project:lateOnly:excluding:)`, moved out of the view body.
- `flat` and `move` for the keyboard selection.
- `PrepStart.state` gives whether Start is enabled and, if not, why.
- `RewardPreview` is reused for the receipt.
- `PrepTests`.

**Views:** a shell plus `PrepPick`, `PrepLineup`, `PrepRound` and `QuickLook`.
- **Header:** prep XP, active minutes and the break countdown.
- **Step strip:** Pick → Line up → Start.
- **Pick:**
  - `/` focuses search; project chips and "late only";
  - mirror notes on external items;
  - ↑↓ and ⏎ to add; ⎵ or double-click opens Quick Look.
- **Line up:**
  - cards reorder by drag (new `RoundStore.move`);
  - Claude/solo and ×1.25 toggles, bounty and remove;
  - "invent a goal" with a project picker;
  - the quest giver and its offers move here.
- **Round:**
  - presets and ±5;
  - the receipt;
  - Start pinned at the bottom (⌘⏎), which says what it will start and, when disabled, why.
- **Quick Look:**
  - the `ticket.get` body, links and collapsed comments;
  - the last-session summary;
  - objective checkboxes, stored in `Slot.focus`;
  - "ask the quest giver to split it";
  - "open in tracker", hidden when there is no URL;
  - ⏎ adds the ticket, ↑↓ steps through the list, Esc closes.
- **Start** passes `focus` to `fight.join`.

## Open for the user

1. History starts when PR 1 ships; older sessions show no thread.
2. The All tab is lost when the daemon restarts.
3. Objectives ticked in Quick Look steer Claude's first turn but are not scored.
4. Account colours from the board stay as set and may look loud on oat in Cozy.
5. Two Neon greys change slightly (PR 2).
6. PR 5's focus handling between the input, search and shortcuts is the main manual-test risk.
