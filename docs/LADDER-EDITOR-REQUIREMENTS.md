# ADHDev: the ladder editor

These requirements come from the Claude Design canvas "ADHDev Ladder Editor" (Shape, Ladder, Workbench, Pseudo, Route) and from the SwiftUI prototype on branch `proto/ladder`, as confirmed in conversation on 2026-12-09. The prototype is evidence, not a starting point. This document extends `APP-REQUIREMENTS.md`.

## Purpose

- ADHDev becomes a code editor that deeply supports wishlang. By default you read code as pseudocode, and you edit real code as in any editor.
- A conversation with Claude (Shape) produces a ladder: a task in the cockpit, cut into units of about 25 minutes. Each unit starts with a red check.
- A ladder is worked TDD-style, one unit at a time. Martin works it by hand (**manual**), or Claude works it (**automatic**). Route explains what an automatic run did.
- The learning rules come from the Zed ladder retro:
  - start from the very basics;
  - introduce one new idea per unit, met through an error the learner triggers;
  - tests never dictate idioms the learner doesn't need yet;
  - cards explain the pieces, never the solution.

## Two layers

- **Layer 1, the classic editor.** Manual mode needs it. It knows no wish concept.
- **Layer 2, the wish concepts:** pseudo view, Shape, ladders, the automatic mode and Route. They are built on Layer 1.
- Layer 1 keeps tree-sitter and the LSP. They are simply not part of the wish concepts.

## Layer 1: classic editor

### Workspace and files
- A workspace is a repo from the `repos` table; a ticket's repo opens it.
- The file tree is built from `git ls-files --cached --others --exclude-standard`.

### Editor
- A monospaced text view. Undo works. Smart quotes, dashes, text replacement and spell checking are off.
- Gutter:
  - line numbers, with the caret's line brighter;
  - a red ● on lines with an error;
  - a green ▶ on test functions. Clicking ▶ runs the unit test.
- The caret's line is highlighted. The bracket next to the caret and its partner are marked.
- Editing keys:
  - Enter keeps the line's indent, one level deeper after `{`, `(` or `[`.
  - Tab inserts 4 spaces; ⇧Tab removes one level.
  - ⌘/ toggles line comments on the selected lines, as one undo step.
- ⌘F opens the find bar. ⌘S saves. ⌘-click goes to the definition, opening another file if needed.
- Diagnostics show as dotted underlines (red for errors, warn colour for warnings) with the message as tooltip, and in a Problems panel as `file:line:col message`.
- Hover: the type or docs under the caret appear in a strip below the editor, after a short pause.

### Highlighting
- tree-sitter does the highlighting, so a file is coloured as soon as it opens. The prototype covers Rust and Java.
- For Rust, rust-analyzer's semantic tokens are laid on top when they arrive.
- Colours come from the active skin: keywords, functions, types, strings, numbers, comments, macros or attributes, namespaces or lifetimes.

### LSP
- The app runs the language server over stdio, one per workspace and language.
- A language server only ever sees files of its own language. Edge case seen in the prototype: rust-analyzer fed a Java file reported 128 false syntax errors.
- Methods used: initialize, didOpen, didChange (full text), didSave, publishDiagnostics, hover, definition, semanticTokens/full, and server requests answered (`workspace/configuration`, semantic-token refresh).
- The header shows the language state, e.g. `tree-sitter Rust · rust-analyzer ready`, or `no language server`.

### Run toolbar
- Buttons run the unit test (⌘R), check (⌘B), the full test suite and the linter through the daemon in the workspace. Running saves the file first.
- The Output panel shows the run's combined output (its tail). The last run's result and time stay visible in the toolbar.

## Layer 2: pseudo view

- **Pseudocode is the default view, for any text.**
  - Claude returns nested line ranges, each with a one-line summary.
  - The top line summarises the whole file.
  - Below it come sections (a type, a group of functions, a config or doc section), and inside those come steps.
- **Zoom levels:** ⌘1 File, ⌘2 Sections (the default), ⌘3 Steps, ⌘4 Code.
  - At File, Sections and Steps, a node is open when its depth is below the zoom level.
  - Clicking a line opens or closes that node for this file until the zoom changes.
  - The zoom bar shows where the summary came from: `summarised by Claude · cached` (or the time it took), `snapped to syntax`, or the fallback state.
- **Rows:**
  - ▾ marks an open summary and ▸ a closed one. Rows indent by depth, in a reading face; the whole-file line uses the primary colour.
  - Code under an open leaf shows with its token colours.
  - Lines inside an open node that no child covers become one closed `⋯ N lines` row, which opens on click. A run of only blank lines or brackets is dropped.
  - The gutter shows source line numbers: a summary row shows where its range starts. Error ● and test ▶ marks follow the source lines.
- **Editing:**
  - Edit at Code zoom. At pseudo zooms the text is read-only.
  - Double-clicking a code row switches to Code at that spot. Go to definition also switches to Code.
- **Where the summaries come from:**
  - A daemon tool asks Claude (a small, fast model) with a JSON schema. The result is cached by file content and prompt version.
  - Indentation blocks stand in until Claude answers, when ranges don't fit, or when Claude fails. Each case says so in the zoom bar.
  - Snapping: for languages tree-sitter knows, each range widens until it doesn't cut a syntax node in half. A node that starts on the range's first line and runs past it is treated as a container, and the range stays inside it.
  - After snapping, ranges that leave the file, overlap a sibling or leave their parent are dropped.
  - An edit drops Claude's ranges, because the line numbers shift. Saving asks for new ones.
- **Language servers:** only the language's own server sees the file; other files get none.

## Layer 2: ladders and the unit loop

- A unit has a title, a red check (a test name, or a research question), a card, its files, and status: not started, red, green.
- **Ladder list:** green ✓; the current unit has a dot (red when its last run failed); the others are numbered. Clicking a unit that has a red check makes it current, except during an automatic run.
- **Bar:** a red/green bar like IntelliJ's test runner.
  - NOT RUN, RED or GREEN, with the test name, the run time and the failing message (the first `error[…]`, or the panic line). It glows in its colour.
  - The first run that goes from red to green plays the relief sound.
- **Done when:**
  - "compiles", plus one line per assert in the current unit's test function, labelled with the assert's message.
  - After a run each line shows ✓, ✕ or ○. Asserts before the panicking line count as passed; asserts after it stay unknown.
  - "open the test ↗" jumps to the test file.
- **Card:** the unit's card.
- **Ask (manual):**
  - The in-editor chat on the ticket's Claude session.
  - Every question carries the tutor brief, the open file, its diagnostics and the tail of the last run.
  - The tutor never writes the solution and never edits files. It explains the pieces in Java terms.
  - Help buttons send fixed prompts at increasing levels: Nudge, Point to line, Similar code, Pair.

## Layer 2: automatic mode

- A Manual / Automatic switch sits above the bar. Automatic adds an **Auto-play** checkbox (on by default) and Run / Stop.
- **A run:**
  - Each run gets its own cockpit ticket and Claude session.
  - Unit by unit:
    1. Add the unit's red test to the test module if it is missing.
    2. Run the unit test and record the red.
    3. Prompt Claude with the unit, its card, its gate command and the red output.
    4. When Claude's turn ends, reload the file from disk without saving over it, then run the unit test again.
  - Claude makes only this test green with the smallest change. It never edits or deletes tests.
  - A still-red result goes back to Claude with the test output. After 3 tries the run stops and says so on the unit.
- **Auto-play:**
  - On: each green starts the next unit, until no unit with a red check is left ("ladder done").
  - Off: the run stops at each green with "Auto-play is off: read Route, then press Run for the next unit".
- Automatic mode allows Claude's permission requests on its own. **To decide before real repos:** the scope (which repo, which tools).
- While a run is going, the right column shows its status line (unit, try, what is happening) and the live Claude session.
- Layer 1 is offered to automatic Claude as tools (diagnostics, hover/type, definition, references, run the unit test, check), so Route can show them. The prototype did not get here: Claude used its own Read/Edit/Bash and ran `cargo` directly.

## Layer 2: Route

- **Opening it:** Route replaces the editor from the zoom bar, or from "Route ↗" in automatic mode.
- **One card per unit of the run:**
  - the title;
  - "red → green in N tries · Ns", or the stop reason, or "try N running…";
  - a Started red box with the first error;
  - an Ended green box.
- **Steps:**
  - Steps come in order. Each shows a kind (read, edit, check, run · unit), what was done, and why.
  - At the end of each turn Claude writes a `ROUTE` list (`- what — why`). Without one, the turn's tool calls stand in.
  - Each unit-test run adds a step.
- **Change:** Claude's own pseudocode of the change (its `CHANGE` block), with a toggle to the code diff of the unit.

## Layer 2: Shape

- **Opening it:** "＋ Shape" on the ladder replaces the editor with a planning chat.
- **The first message:** an idea, a ticket, or just the itch. Shape gets its own cockpit ticket and Claude session.
- **Claude's job:**
  - Ask short questions one at a time, push back on scope, and say what it would leave out. It writes no code.
  - Once the goal is clear (at once, if the first message makes it clear), propose a `TASK` block: Title, Goal, Scope, Rejected, and a Ladder of 5–8 units. Each unit is `title | red: … | card: …`.
- **"File as task":**
  - Files the latest `TASK` block as that ticket: the title, plus a body with Goal, Scope, Rejected and the ladder as a checklist. If there is no block yet, it asks Claude for one first.
  - A field runs until the next field: Claude often puts Rejected items on the lines below their label.
  - Afterwards the view shows the filed task and its units.
- **The app files it.** Shape never has Claude write to the database itself.

## Edge cases seen in the prototype

- `claude -p` for summaries must not load user settings, hooks or plugins (they add minutes and noise).
- The first `didOpen` after the server starts must respect the language check too. That's where the Java false errors came from.
- A Claude turn can end between two polls. Waiting for a turn treats a few quiet polls as done.
- Claude sometimes adds helper types (e.g. a wrapper struct for the JSON). Route then shows them as a step with its reason.
- The gutter's `NSRulerView` border draws outside the ruler in a SwiftUI host. The ruler draws itself.

## Rejected or left out

- Zed as a base, or a trimmed Zed: too large, and its editor drags in workspace, rpc, git and dap. Zed stays a reference; the Zed fork is paused.
- Dropping LSP or tree-sitter because pseudo doesn't need them: they are Layer 1.
- A language split or extensions for the wish concepts: pseudo works on any text.
- Claude writing tickets through the `adhd` CLI from Shape.
- Splits, multi-cursor, terminal (tmux exists), debugger, collab, inline AI completions, vim mode, settings UI, extensions.
- Remapping Claude's ranges through edits. Re-summarising on save is enough for now.

## Not in the prototype; still to build

- Units stored in the daemon (`units` table and `unit.*` tools) instead of a hardcoded ladder. A filed Shape ladder loads into the workbench, and its red tests get written (by Claude, verified red then green, then the solution thrown away).
- Learner profile: a note per learner that Claude rewrites after each green, read when a ladder is cut.
- Green → short review → Commit, in both modes.
- References, completion, rename and documentSymbol (an Outline panel); `file:line` jump links in Output; ⌘P quick open; project search with `rg`; editor tabs.
- A language-server config map beyond rust-analyzer (jdtls, the wishlang LSP), and more tree-sitter grammars.
- The workbench as a full-window screen, as in the mock, instead of inside the app shell.
- Markdown in the Ask and Route text.
