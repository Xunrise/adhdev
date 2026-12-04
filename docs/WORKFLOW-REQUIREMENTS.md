# Workflow: requirements (prompt layer and daemon)

Derived from the `proto/workflow` prototype: two headless Claude sessions in a scratch repo, driven end to end on 2026-12-03 with no user CLAUDE.md loaded. The UI side is in `WORKFLOW-UI-REQUIREMENTS.md`; the gate reply texts below are the contract between the two.

## Goal

A session in a repo that ADHDev knows follows the prototype → requirements → plan → build → ship loop without the user asking for it. ADHDev's SessionStart hook carries the instructions, so the user's own CLAUDE.md does not have to.

## When the workflow applies

- The hook adds the workflow when the session's repo belongs to a project. It resolves the project from the claimed ticket's project first. Otherwise it tries, in order: the project whose home repo is this repo, then a project with tickets in this repo, then a project named like the repo.
- Worktrees resolve to their main repo, so proto and feature worktrees get the same text.
- A session in an unknown repo gets only today's tracker text.
- These skip straight to the plan: bug fixes with one obvious root cause, refactors, config and doc edits, and questions.

## Ticket per session

- If no ticket is claimed and the first message asks for work, Claude ends its first reply with one line: "Track this as ‘<title>’ in <project>?". Questions and status checks get no proposal.
- On yes, Claude files the ticket with `ticket.add`, claims it and sets the phase to `proto`. It asks only once per session.
- Sessions launched for a ticket (`TK_ISSUE`, ACP) skip the proposal.

## Phases and gates

Five phases in order: `proto`, `spec`, `plan`, `build`, `ship`. Each gate is a stop where Claude waits for the user.

| Phase | Claude does | Stops with | User reply (app gate text) |
|---|---|---|---|
| proto | Builds a throwaway worktree (`../<repo>-proto-<slug>`, `proto/<slug>`), serves and drives it, reports what it saw, and asks. Loops on feedback. | A question about the behaviour | "Feels right. That's the behavior I want." |
| proto (confirmed) | Notes anything the confirmation leaves open, such as a flaw seen in the prototype run, and states what it will assume. | "Write the requirements?" | "Write the requirements from what we confirmed." |
| spec | Writes requirements from the real behaviour: behaviour, edge cases and what was rejected. | The requirements | "Requirements look good. Plan it." |
| plan | Reads the prototype and plans a clean implementation, with tests. | The plan | "Plan approved. Build it." |
| build | Deletes the proto worktree and branch, builds in a fresh worktree off the default branch, runs tests and linters, and commits atomically. | A result with the test outcome | "Ship it." |
| ship | Ships per the project's ship mode, removes the worktree and branch, and closes the ticket with a one-line summary. | Done | – |

- Short free-text replies work like the gate texts: "feels right", "plan it", "approve, build it", "ship it" and "merge" were all handled in the prototype.
- Claude sets the phase when it enters a step. The prototype used a `phase: X` comment; the real version stores it as a field. When it stops at a gate it marks the ticket `ready`, and the app shows the gate strip only while `ready` is set.
- Moving to the next phase clears `ready` and counts a phase clear. XP per clear is 60, a placeholder.

## Ship modes (per project)

- `local`, the default when the repo has no remote: `merge --no-ff` into the default branch, run the tests there, push if a remote exists, then run `after_ship` if set (e.g. `./install.sh`).
- `pr`: push the branch, open a PR and leave it open. The ticket closes when the PR merges.
- In both modes: never force-push. Remove the merged worktree and branch, and clean up every worktree merged in the same ship.

## Also carried by the hook

- Ideas outside this session's work are filed as tickets in the project, with one line saying so, and are not acted on.
- Subagents always get a model: haiku for mechanical work, sonnet by default, opus for design and hard debugging.
- Ask before running profilers or other tools with large output. Parallel worktrees share one build cache.
- App-launched (ACP) sessions get the same workflow text through their system prompt.

## Where the work is

- `ticket.where` reports, for a ticket: its branch, worktree, commits ahead of the default branch, and whether it is merged.
- `project.loose_ends` lists:
  - unmerged worktrees and branches;
  - merged worktrees and branches that were never removed;
  - `doing` tickets whose session has ended.

  It is read only; cleanup runs as a Claude action the user confirms.

## Observed in the prototype

- On "Feels right", Claude pointed out two flaws from its own prototype run and said what the requirements would assume, instead of silently keeping them. Keep this.
- Without a remote, Claude said it skipped the push rather than failing.
- Claude kept user data safe on its own (it used `CALC_HISTORY` so tests did not touch `~/`).

## Rejected or deferred

- Requirements and plan in one stop. Tried in prototype round 1; the user wants two stops.
- Ticket filing without asking. The user wants a one-line proposal.
- PR as the only ship mode. Ship mode is per project instead.
- Archiving Claude-desktop sessions from ADHDev. Not possible from the hook; archiving stays a one-line ask.
- Factory pipeline variants. These stay in the user's own CLAUDE.md.
- Routing messages between side sessions.
