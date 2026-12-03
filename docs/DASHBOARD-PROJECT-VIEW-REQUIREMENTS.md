# Cockpit Dash: account and project views

These requirements come from three sources: the Claude Design canvas "Cockpit Project View" (https://claude.ai/artifact/Ld67b7RDpSs2bwEwx9YYxn), the SwiftUI prototype on branch `proto/project-view`, and the confirmation given in conversation on 2026-12-03. The prototype is evidence of behaviour, not a starting point for the code. This document extends `DASHBOARD-REQUIREMENTS.md`, and where the two conflict, this one wins for the account (client) screen and the new project screen.

## Terms

- **Account:** a client in the sidebar, such as SQUER or eClever. Its name comes from the Notion ingest.
- **Board project:** a project inside an account, as the board delivers it. Its name is the Notion project name, for example "SQUER - The Factory".
- **Local project:** a cockpit ticket project, usually named after a repo, for example `the-factory`. Board projects and local projects are different namespaces.

## Account view

Clicking an account in the sidebar opens the account view. From top to bottom it shows:

- **Title row:** the account colour, the display name, and "N projects · M open".
- **Slim options row:** the most common settings only.
  - Description, Palaver project and due-date edits.
  - A ⚙ Manage button that opens the Manage overlay.
  - An edit in this row saves immediately. A text field saves on submit.
- **Projects table:** a "Projects · N" header with a "/" filter. Each row shows name, description, linked sources (Palaver, Notion, Jira), open count, overdue count and next due date. Clicking a row opens the project view.

The account view no longer shows dashboard-style stat tiles or the flat grouped task list. Tasks live in the project views.

## Project view

- **Breadcrumb:** "Account › Project". Clicking the account part goes back to the account view.
- **Title row:** the project name, plus "N open · M waiting".
- **Slim options row:**
  - Description, status (active, paused or closed), Palaver project and due-date edits. Due-date edits includes an "inherit" option.
  - A ⚙ Manage button.
- **Tabs:** Open · n, Waiting · n and Archive · n. Archive shows the project's done items. A "/" filter sits next to the tabs.
- **Task rows:** checkbox, title, source line, due chip, and the existing slide-to-complete control. A done row shows undo instead of the slider.
- **Due chip:** shows the date, or "+ due" when there is none. Clicking it opens a popover with today, +1d, +3d, next Monday, +1w, +1m and a date picker.
- **Multi-select:** ticking one or more rows shows a floating bar with these actions:
  - "N selected", Complete, Due +1d, +1w, Due… (the same popover), Import as local, and ✕ to clear the selection.
  - Every action applies to all selected rows at once.

## Manage overlay

The same component serves the account and the project, opened from ⚙ Manage or from the sidebar menu.

### Content

- **Account:**
  - Details: description, type (employer, client or personal), status.
  - People and links: contacts, Palaver, Notion client, Jira mode (ingest, daemon or off) and Jira site.
  - Defaults for projects: due-date edits, archive done after (1, 7 or 30 days), default repo.
- **Project:**
  - Details: description, status, start date, target end date, tags.
  - Links: contacts, Notion project, repo, Jira mode (with inherit) and JQL.
  - Settings: archive done after (with inherit).
  - Import as local tasks: see the Import section.
- Project settings inherit from the account unless they are overridden.

### Unsaved changes

- A field whose draft differs from the saved value shows its label in the warn colour with a "●" prefix. The field gets a warn border and tint, and a "was: old value" line appears below it.
- The header shows "● N unsaved" and a Revert button. The save button reads "Save · N" and is dimmed when nothing has changed.
- Editing a field back to its saved value clears its highlight.
- **Revert** resets the draft and keeps the overlay open.
- **Cancel**, clicking the backdrop, and Esc each reset the draft and close the overlay.
- **Save** persists the changes and closes the overlay.

### Motion

- **Opening:**
  - The backdrop fades in.
  - The panel springs in from slightly below, at 94 % scale.
  - The columns rise in one after another, left to right, with the extra column last.
  - With the Neon skin, the panel border glows once as it lands.
- **Closing:** a quick ease-in fade and shrink, then the overlay is removed.
- The Cozy skin uses a slower spring with no overshoot and no glow.

## Due-date changes

- A due change, single or bulk, updates the item's due date. Bulk changes compute their dates on the client and send them in one call.
- The due-date edits setting decides what happens next. It is set per project and inherits from the account.
  - **Write back to Notion:** queue a `due` outbox operation for the ingest job.
  - **Local override:** cockpit keeps its own date and later ingests do not overwrite it.
  - **Local tasks only:** due dates can be changed only on local tickets, and secretary items stay read-only.

  The prototype always used write-back. The other two modes must actually work.

## Import as local tasks

- Import mirrors external items into local tickets, using the existing mirror behaviour: idempotent, with a link to the source.
- The project's Manage overlay lists its open items that are not yet mirrored, with checkboxes and an "⇣ Import N" button. The multi-select bar offers the same action.
- Every import needs a target local project, chosen with "into ‹project›".
  - Each project remembers its chosen local project.
  - When none is set, suggest the closest name match, and the user can change it.
  - Import is disabled until a target is set.
  - The prototype only guessed. When local projects differ only in case, as `The-Factory` and `the-factory` do, it picked the wrong one.

## Sidebar

- **Right-click on an account:** Open, Manage… (opens the view with Manage up), Rename, Colour (the 10 account palette colours, with the current one ticked), New task in account…, Copy name.
- **Double-click on an account:** renames it inline. Enter or losing focus commits, Esc cancels, and an empty name resets to the original.
- **Rename** sets a display name only. The ingest owns account names and would undo a real rename. The display name shows everywhere the account name is shown.
- **Colour** changes persist on the account.

## Single-project accounts

- An account with exactly one board project is one entity. Clicking it opens that project's view directly, with no breadcrumb and the account display name as the title.
- The Manage overlay merges the two levels:
  - **Account column:** display name, type, colour, key contacts.
  - **Details:** description, status, start, target end, tags.
  - **Links:** Notion client and Jira site (account), then Notion project, repo, Jira mode and JQL (project).
  - **Settings:** due-date edits and archive done after.
  - **Import column.**
- There are no "inherit" options, because there is nothing to inherit from. The slim row shows description, status, Palaver and due-date edits.
- Saving splits the fields. Account fields go to the account, so a second project would find them. Everything else goes to the project. A display-name or colour change updates the sidebar.
- When a second project appears, the account view returns. The single project's settings become the account defaults, so nothing changes silently.

## Edge cases from the prototype

- Board project names repeat the account prefix ("SQUER - Recruiting"). Showing them under the account is acceptable for now.
- Mirrored items leave the import list and keep showing in the task list.
- The Palaver picker must still offer "none" when Palaver returns nothing or fails.

## Rejected along the way

- Stat tiles (open, overdue, waiting, done, sources) at the top of the account or project view.
- Large always-open settings panels. Only the most common options stay inline, and everything else goes in Manage.
- A separate Manage screen or board. Manage is an overlay.
- Project cards on the account view. Use a table.
- A real account rename, because ingest owns the name.

## Out of scope

- Jira sync itself. Only the Jira mode, site and JQL settings are in scope.
- Keyboard navigation (j/k) on the new screens. Only "/" and Esc are in scope.
- Sidebar highlighting of the account while a project view is open. Deferred, but cheap.
