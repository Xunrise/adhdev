# Plan: account and project views, settings, due-date modes, import

This plan implements `DASHBOARD-PROJECT-VIEW-REQUIREMENTS.md`. The prototype on `proto/project-view` is evidence only, and none of its code is carried over.

## Decisions

1. **Settings are typed columns, not a meta map.**
   - The daemon reads `due_edits` to enforce it, `archive_days` to filter the board, and `import_target` to import.
   - Account settings go on the existing `accounts` table.
   - Board-project settings go in a new table, `board_projects`, keyed by `(account, name)`.
   - Local `projects` stay as they are, because they are a different namespace.
   - On a board project, a NULL value means "inherit from the account".
2. **A local due-date override never touches the field ingest writes.**
   - The override is stored in `items.due_local`.
   - The ingest upsert's `ON CONFLICT … SET` list never names `due_local`, so the override survives every ingest.
   - Cockpit tickets get a real `tickets.due` column.
3. **The effective due-date mode** is the project's `due_edits`, else the account's `due_edits`, else `write_back`.
   - The daemon resolves it with `projects::due_mode`, and enforces it there.
   - The dash resolves it with `Settings.effective`, for display only.
4. **Single-project accounts need no transition logic.**
   - In flat mode, inheritable settings (`due_edits`, `archive_days`) are saved on the account, and the project's values are set to NULL in the same transaction.
   - When a second project appears, the account defaults already hold those values, so nothing changes silently.
   - No code runs on ingest or board build. The rule is idempotent by construction.
5. **`archive_days` replaces `DONE_WINDOW_DAYS`, per project.**
   - The board loads done items from the last 30 days and filters each project by its own window.
   - The default of 7 days keeps today's behaviour.
   - The Archive tab lists the done items; the Open tab lists open items only.
6. **In `local_only` mode, mirrored items count as local.**
   - A due change on a mirrored item goes to `due_local`.
   - Only unmirrored external items are refused.
7. **Bulk due changes carry one date per ref.**
   - The tool takes `dues: {ref: date|null}`.
   - This is because "+1d" applied to several rows produces different dates.
8. **The import suggestion never guesses between two candidates.**
   - The rules are tried in this order:
     1. The board project's `repo`, or the account's `default_repo`, if a local project has exactly that name.
     2. An exact, case-sensitive name match.
     3. A case-insensitive match.
     4. A match on the normalised name: lowercased, with the account prefix and non-alphanumerics removed.
   - If a rule matches more than one local project, there is no suggestion and the user picks.
   - This fixes the case where the prototype chose `The-Factory` over `the-factory`.

## Backend

### Migration v9 (`src/db.rs`)

```sql
ALTER TABLE accounts ADD COLUMN display_name TEXT;   -- also kind, status, description, contacts, palaver,
  -- notion_client, jira_mode, jira_site, due_edits, archive_days INTEGER, default_repo (one ALTER each)
CREATE TABLE board_projects(account TEXT NOT NULL, name TEXT NOT NULL, description TEXT, status TEXT,
  start TEXT, end_date TEXT, tags TEXT, contacts TEXT, palaver TEXT, notion_project TEXT, repo TEXT,
  jira_mode TEXT, jql TEXT, due_edits TEXT, archive_days INTEGER, import_target TEXT,
  PRIMARY KEY(account, name));
ALTER TABLE tickets ADD COLUMN due TEXT;
ALTER TABLE items ADD COLUMN due_local TEXT;  -- NULL = no override, '' = cleared locally
```

### Settings (`src/projects.rs`)

- New functions:
  - `update_account(conn, name, &Map)`
  - `update_board_project(conn, account, name, &Map)`
  - `due_mode(conn, account, project)`
  - `archive_days(conn, account, project)`
- Only known columns can be written. An unknown field is an error, and `null` clears a value.
- Accepted values:

| Field | Accepted values |
|---|---|
| `kind` | employer, client, personal |
| `status` | active, paused, closed |
| `jira_mode` | ingest, daemon, off |
| `due_edits` | write_back, override, local_only |
| `archive_days` | 1, 7, 30 |
| `colour` | a hex code from the account palette |
| dates | YYYY-MM-DD |

- An unknown account returns NotFound. A board-project row is created on first write.

### Due dates and the outbox (`src/items.rs`)

`set_due(conn, now, &[(ref, Option<date>)])` runs as one transaction and handles each ref by type and mode:

| Ref | Mode | Effect |
|---|---|---|
| `cockpit:KEY` | any | Sets `tickets.due`. |
| External item | `write_back` | Sets `items.due` and queues a `due` outbox row with the new and previous date. |
| External item | `override` | Sets `due_local`. |
| Mirrored external item | `local_only` | Sets `due_local`. |
| Unmirrored external item | `local_only` | Refused, and the whole call fails. |

Three other changes in the same file:

- **Outbox collapsing (`push`).** Today `push` collapses every operation except `mirror`. A `due` row would therefore delete a pending `done` row, which is the bug confirmed in the prototype.
  - Collapse only `done` and `undo`.
  - For `due`, replace any pending `due` row of the same item, so the last write wins.
- **Ingest guards.**
  - While a `due` row is pending, ingest keeps the stored due date.
  - Narrow the existing status guard to `done` and `undo` rows. Otherwise a Cowork job that leaves `due` rows unacknowledged would freeze the item's status.
- **Mirror without its own transaction.** Split the inside of `mirror` into `mirror_in(tx, …)`, so a bulk import can run inside one outer transaction.

### Tools (`src/tools.rs`)

Each new tool is also added to the `tools_are_listed` test.

| Tool | Arguments | Notes |
|---|---|---|
| `account.update` | `{account, …fields}` | |
| `board_project.update` | `{account, project, …fields, account_fields?}` | `account_fields` applies the flat-mode account values in the same transaction. |
| `item.set_due` | `{dues: {ref: "YYYY-MM-DD" or null}}` | All or nothing. |
| `item.mirror` | also accepts `refs` | One transaction, idempotent, returns `[{ref, ticket}]`. |

### Board JSON (`src/board.rs`)

- Accounts gain `display_name` and a `settings` object.
- Projects gain a `settings` object, where null means "inherit".
- An item's due date is its override when one is set, otherwise the ingested date:

  ```sql
  CASE WHEN due_local IS NULL THEN due ELSE NULLIF(due_local,'') END
  ```

- Tickets use `t.due`.
- Settings are loaded once per board build, so the dash needs no extra calls.
- Regenerate `dash/Tests/DashCoreTests/Fixtures/board-sample.json` from the new board output.

### Ingest contract (`docs/DASHBOARD-INGEST.md`)

- Add the `due` operation: set Due on the Notion page, and clear it when `due` is null.
- Document the ingest guard for pending `due` rows.
- Narrow the status-guard wording to `done` and `undo`.

## DashCore (pure logic, unit-tested)

- **`Models.swift`:**
  - `Account` gains `displayName`, `title` and `settings`.
  - `Project` gains `settings`.
  - The new fields are optional, so older payloads still decode.
- **`Manage.swift`:**
  - `SettingKey`: each key records its level (account or project) and whether it can inherit.
  - `ManageDraft`: tracks saved and draft values, whether anything changed, the count of changes, the "was: …" text, revert, and the payload split between account and project, including flat mode.
  - `Settings.effective`: resolves inheritance.
  - `Flat.isSingle`: decides whether an account is shown flat.
- **`ImportTarget.suggest`:** applies the rules in decision 8.
- **`QuickDue`:** today, +1d, +3d, next Monday, +1w and +1m, computed from `board.today` rather than the device clock.
- **Tests:**
  - `ManageTests`: the change count, editing a field back to its saved value clears it, the flat split, and inheritance.
  - `ImportTargetTests`: repo first, exact match, the `The-Factory` / `the-factory` case returns no suggestion without an exact match, and prefix removal.
  - `QuickDue` cases: the next-Monday boundary and a month end.

## CockpitDash (UI)

- **Motion:**
  - Add `Tuning.Manage`: spring, column stagger, open scale 0.94, close duration and glow.
  - Add skin-aware `Motion` fields: Cozy uses a slower spring with damping 1 (no overshoot) and no glow.
  - Pin the numbers in `TuningTests`.
- **`Wording`:** new labels for both skins, with `SkinLintTests` passing.
- **`ManageOverlay.swift`:**
  - A generic overlay driven by `ManageDraft`.
  - Changed fields show the warn colour, a "●" marker and a "was: …" line.
  - The header shows "● N unsaved", Revert, and "Save · N".
  - Esc, clicking the backdrop and Cancel all revert the draft and close.
- **`AccountScreen.swift`:** title row, slim options row, and the projects table with a `ListFilter`.
- **`ProjectScreen.swift`:**
  - Breadcrumb (hidden in flat mode), the Open, Waiting and Archive tabs, and a `ListFilter`.
  - Rows reuse `CompleteSlider`.
  - A `DueChip` built on `Chip`, with a `DuePopover` offering the `QuickDue` options and a `DatePicker`.
  - The due chip is disabled when the effective mode is `local_only` and the item is an unmirrored external item.
- **Selection bar:** extract the container of `SelectionBar` from `TicketsScreen.swift` so both screens use it.
- **Import:**
  - Reuse `ProjectPicker`, with a new `pickFirst: false` flag so it does not pre-select a project.
  - Write `import_target` when it changes, then call `item.mirror` with `refs`.
- **Navigation:**
  - Add `Screen.project(account, project)` and `Navigator.manageOnOpen`.
  - `.client` routes to the flat project view or to `AccountScreen`.
  - Remove `clientSections`.
- **Sidebar:**
  - A context menu with Open, Manage…, Rename, Colour (the palette, current colour ticked), New task and Copy name.
  - Double-click renames inline and commits `account.update {display_name}`. An empty name commits null.
  - `Account.title` replaces the raw account name in the Sidebar, QuickPicker, Home and the TaskViews back button.
- **DebugHooks:** `COCKPIT_SCREEN=project:<account>/<project>` and `COCKPIT_MANAGE=1`.

## Commits

Each commit must pass `cargo test`, `cargo clippy --all-targets -- -D warnings`, `cargo fmt --check`, and `swift build` and `swift test` in `dash/`.

1. `feat(db): account and board-project settings with update tools`
2. `feat(board): display names, settings and per-project archive window`
3. `fix(items): collapse only done/undo in the outbox; status guard on done/undo only`
4. `feat(items): item.set_due with write-back, override and local-only modes` (includes the ingest doc)
5. `feat(items): item.mirror takes refs in one transaction`
6. `feat(dash-core): settings models, manage draft, import target, quick due`
7. `feat(dash): manage overlay with skin-aware motion and wording`
8. `feat(dash): account view and project route`
9. `feat(dash): project view, due chip and selection bar`
10. `feat(dash): sidebar account menu, rename and colour`

## Risks

- **The Cowork job must learn the `due` operation.**
  - Until it does, `due` rows stay pending, and the ingest guard keeps Notion's due date from overwriting those items.
  - Commit 3 makes sure pending `due` rows do not also freeze the item's status.
- **Full-state ingest clears absent fields.** This is why the override lives in its own column.
- **Board size:** the 30-day window only adds done items for projects set to 30 days.
- **Not built:** Jira sync, j/k keys, and highlighting the account in the sidebar while a project view is open.
