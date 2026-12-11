# ADHDev: workflow phases in the UI

Derived from the Claude Design canvas "ADHDev workflow UI" (https://claude.ai/artifact/XNhMd7oGJvfgxycWnrFaPd, pages v1 and v2) as confirmed in conversation on 2026-12-03. Visual prototype only: no Swift, no daemon change. Covers the UI; the prompt layer (what the canned replies make Claude do) is specified elsewhere. Extends `APP-SKINS-REQUIREMENTS.md`: both skins share layout and behaviour and differ only in look and words.

## Purpose

- ADHDev carries the dev workflow. A ticket has a **phase** (Proto, Spec, Plan, Build, Ship) and a **where** state (where its code is in git). The workflow's gates become buttons.
- Workflow phases are **boss phases**: a ticket is one boss across several rounds, changing form at every gate. Only Ship is the defeat.

## Phases and gates

- Five phases in order: Proto, Spec, Plan, Build, Ship. A gate moves the ticket to the next phase.
- Exactly one primary gate shows at a time, or none. The reply box stays in every phase; a gate never replaces typing.

| Phase / moment | Gate shown | Sends |
|---|---|---|
| Proto, iterating | Feels right | "Feels right. That's the behavior I want." |
| Proto, after Feels right | Write requirements | "Write the requirements from what we confirmed." |
| Spec, requirements written | Plan it | "Requirements look good. Plan it." |
| Plan, plan shown | Build it | "Plan approved. Build it." |
| Build, Claude still working | Ship it, disabled ("working…") | – |
| Build, done and checks green | Ship it | "Ship it." |
| Ship | none | – |

- Feels right and Write requirements are two separate clicks.
- The canned text is the same in both skins; only the button label changes.
- Keyboard: ⌘⏎ presses the shown gate.

## Task screen

- A **phase stepper** sits above the existing status and priority chips: past phases green with ✓, current phase filled in the primary colour, future phases dashed. Lines between steps are green up to the current phase.
- A **where chip** sits at the right end of the stepper row, branch name monospaced in both skins. States:

| State | Neon | Cozy | Tone |
|---|---|---|---|
| Proto worktree, never merged | `proto/x · throwaway` | `proto/x · just a sketch` | xp |
| Work exists, not shipped | `feat/x · 3 ahead · not on main` | `feat/x · 3 ahead · not on main yet` | warn |
| Ship mode PR, waiting for merge | `feat/x · PR #14 open` | `feat/x · PR #14 waiting` | primary |
| Shipped, nothing left | `on main ✓` | `on main ✓` | good |
| Shipped, worktree still there | `feat/x · merged · worktree left` | `feat/x · on main · worktree still out` | danger |

- The **Claude panel** shows the gate in a box above the reply box: a lead line ("Next · build → ship"), what it sends, and the gate button (min 44 pt tall).

## Fight screen

- Top bar boss tabs show key, state and phase.
- The target boss shows five **phase pips** over its head (cleared green, current primary, future outlined) with "Build · 4/5".
- From Build on, the left column's objectives are the **plan's steps**, and they are the boss's HP.
- The gate shows in a **gate strip** above the bottom bar, in the slot the permission strip uses: ticket key, what is ready ("Build done · checks green"), what it sends, the gate button (⌘⏎), "or type a reply".
- When a permission request and a gate both wait, the **permission request takes the strip**; the gate returns once the permission is answered.
- The defeat / tuck-in slider is disabled until Ship ("Defeat · unlocks at Ship" / "Tuck in · once it's served"). Solo tickets without phases keep today's slider.
- The Reader logs each phase clear as its own line ("⚔ PHASE CLEAR · Plan → Build · +60 XP").
- **Ship by PR:** after Ship it the boss stays on stage faded, state "Fleeing to CI · PR #N" (Cozy "Waiting for a taste"). The defeat lands when the PR merges, also after the round has ended.

## Boss forms

- One boss per ticket, one form per phase. The form follows the phase, not the session state; the state pill shows the state.

| Phase | Neon crab | Cozy cat |
|---|---|---|
| Proto / Sketch | wireframe hologram (dashed outline) | batting a ball of yarn |
| Spec / Recipe | solid, holding a spec scroll | sitting by a recipe card |
| Plan | blueprint shell with grid plating (purple) | on the rug with a mug |
| Build / Bake | full armour (today's boss colour) | curled by a warm loaf |
| Ship / Serve | crowned gold | in a basket with a bow: tucked in |

- A Cozy cat keeps its coat in every form and never sits in front of the window.

## XP

- Every gate passed is a **phase clear** and pays XP; clears count for the combo / purr streak. The amount (60 in the mock) is a placeholder for tuning.
- A boss may clear several phases in one round; each clear pays once.
- The ticket's bounty pays at the defeat (Ship), as today.

## Prep screen

- Lineup cards show the boss in its current form, the phase, and the next gate ("Build → next: Ship it"), plus a short note (plan progress, "plan waiting for you").
- The round receipt gains a "Phase clears N × XP" line, counted into both combo totals.
- The Start line names the next gates ("next gates: Ship, Build, Feels right").

## Home: Loose ends

- A card on Home between the charts and Open projects, hidden when empty, with a count and when the repos were last scanned.
- Three groups, each row with icon, name (monospaced), detail, age, a line saying what Clean up does, and one **Clean up** button:
  - **Unmerged:** worktree with branch ahead of main, or branch only. Clean up removes the worktree and branch and asks first, naming how many commits are lost.
  - **Merged, not removed:** worktree whose branch is merged. Clean up removes worktree and branch without asking.
  - **Doing, session ended:** ticket in doing with no live Claude session. Clean up moves it back to todo; the session stays resumable.

## Project settings

- Per project, under ⚙ Manage, a Ship panel:
  - **Ship mode**, two choices: Local merge (Ship it merges into main locally and removes the worktree; no remote needed) or Pull request (pushes and opens a PR; the ticket closes when the PR merges).
  - **After ship, run:** a command run in the repo on main after a successful ship; its output goes to the ticket's activity; empty runs nothing.
- The panel shows the repo path and its main branch.

## Wording

| Neon | Cozy |
|---|---|
| Proto · Spec · Plan · Build · Ship | Sketch · Recipe · Plan · Bake · Serve |
| Feels right · Write requirements · Plan it · Build it · Ship it | Feels right · Write the recipe · Plan it · Bake it · Serve it |
| Phase clear +N XP | Moved on · +N warmth |
| Defeat · full bounty | Tucked in · all the warmth |
| Fleeing to CI | Waiting for a taste |
| Loose ends · Clean up | Loose threads · Tidy up |
| Unmerged · Merged, not removed · Doing, session ended | Not on main yet · On main, still lying around · Asleep, still in progress |
| Ship · Local merge · Pull request · After ship, run | How this project serves · Merge it here · Open a pull request · Once it's served, run |

## Rejected on the way

- One click for Feels right and Write requirements together.
- XP only at ship; phase clears paying nothing.
- At most one phase clear per round.
- Showing the gate and a permission request at the same time.
- The organisation design system for either skin (as in the skins work).

## Not verified in the prototype

- Static canvas only: nothing was clicked, no data was real, and the render was not checked in the app.
- The permission-over-gate case is decided but not drawn.
- Not decided: how the app knows "checks green" or "requirements written" (prompt layer / daemon), and the XP per clear.
