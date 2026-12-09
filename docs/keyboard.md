# Keyboard triage

Mainline is built to run from the keyboard.
Open the panel, then drive the whole deck without touching the mouse.
Every in-panel key is rebindable — see [Customize the shortcuts](#customize-the-shortcuts).

## The default keys

These are the factory bindings.
A key acts on the focused row unless noted.

| Key        | Action           | Notes                                                              |
| ---------- | ---------------- | ----------------------------------------------------------------- |
| `J` / `↓`  | Move down        | Steps to the next PR.                                              |
| `K` / `↑`  | Move up          | Steps to the previous PR.                                         |
| `Space`    | Peek             | Opens the glance card. See [Peek](#peek).                         |
| `↩`        | Open             | Opens the PR in the browser (or Linear — see [Integrations](./integrations.md)). |
| `E`        | Open preview     | Opens the PR's preview deployment. Silent no-op if none.        |
| `W`        | Post comment     | Opens the comment picker for the focused PR: canned comments scoped to its org/repo, type to filter, ↵ posts. Needs write actions. See [Comment templates](./settings.md#comments). |
| `A`        | Run prompt       | Opens the prompt-template picker for the focused PR (or its whole stack). See [Prompt templates](./settings.md#prompts). |
| `D`        | Open agent session | Opens the focused PR's existing Amp thread or Agent0 chat without sending a prompt. Needs session reuse enabled. See [Agent sessions](./agents.md). |
| `N`        | Mark seen        | Clears the unread state.                                          |
| `S`        | Postpone / resume | Postpones with your default duration, or resumes if already postponed. |
| `X`        | Dismiss          | Removes the PR from the view.                                     |
| `M`        | Merge            | Only when the PR is ready to merge. Needs write actions on.       |
| `V`        | Multi-select     | Toggles multi-select mode.                                        |
| `⇧D`       | Toggle drafts    | Shows or hides draft PRs.                                         |
| `Q`        | Mute / move up   | Inbox only. Mutes the PR, or moves a muted PR back up.            |
| `R`        | Refresh          | Refetches now, whether or not a row is focused.                   |
| `⌘Z`       | Undo             | Reverses the last triage action.                                 |

`↩` and `R` work without a focused row.
Every other key acts on the focused row and is a silent no-op when nothing is focused.

## Peek

Press `Space` to open the peek card for the focused PR.
The card shows an instant glance, then loads the changed-files list.

While the card is open:

- `J` / `K` / arrows step through PRs and update the card in place.
- `E` opens the PR's preview deployment.
- `D` opens the PR's existing agent session without sending a prompt.
- `Space` or `Esc` closes the card.

## Postpone and resume

`S` postpones the focused PR with your default duration.
On an already-postponed PR, `S` resumes it.

Set the default duration in **Settings** → **General**.
The row menu and the clock button always offer every duration regardless of the default.

| Duration | Value          |
| -------- | -------------- |
| 1 hour   |                |
| 4 hours  |                |
| 1 day    | Default.       |
| 1 week   |                |

Postponing a PR also mutes its notifications for good — see [Notifications → Postpone mutes notifications](./notifications.md#postpone-mutes-notifications).

## Undo

`⌘Z` reverses the last triage action, including postpone, dismiss, and mark-seen.
Undone actions stack a batched toast so you can see what reverted.

## Approve, request changes, and close

Approve, request changes, convert to draft, close, and reopen have no default key.
They live in the row menu — right-click a PR — because they change state on GitHub.
Merge is on the menu too, and also on the `M` key; mark ready is on the menu and the `T` key.

All of them need write actions turned on.
See [Write actions](./actions.md).

## The row menu

Right-click any PR row to open its menu.
The menu carries every action for that PR, in this order:

1. **GitHub write actions** — approve, merge, request changes, and mark ready for review (drafts) or convert to draft (open, non-draft PRs).
2. **Triage** — later (every snooze duration), mark seen, dismiss, and mute (Inbox only).
3. **View and open** — view details, open, open on GitHub (only when Linear is your open target), open preview (when one was detected), and pin / unpin.
4. **Copy** — copy link (the GitHub URL, `C`) and copy branch name (`⇧C`).
5. **Run Prompt** — starts an agent session from a template (on a stacked PR: on the whole stack or just that PR). Press it while the pointer is over a stack header or a section/role header to run on every PR in that group.
6. **Comment** — posts a canned comment (scoped to the PR's repo) or opens the picker for a typed one. Disabled while write actions are off.
7. **Close PR**, set apart at the bottom. A closed PR that is still on screen — because it is pinned — shows **Reopen PR** instead.

The "open" item follows your open target, so it reads **Open in Linear** when Linear is configured.

Postponed rows have the same menu, with **Resume** in place of **Later**.
Rows in the **Merged** and **Closed** lists have a shorter menu: open, open on GitHub, copy link, copy branch name, and — for a PR closed without merging — reopen.

## Copying a section

Hover a section header (**Needs attention**, **Waiting**, …) or a role header (**Your PRs**, **Needs your review**) and a copy button appears; right-clicking the header offers **Copy PR List** and **Run Prompt on <section>** too (so does pressing the Run Prompt key while hovering it).
It copies the section's PRs, in on-screen order and including collapsed stack members, as a Markdown list — each PR's link and title plus its author, draft state, CI, review decision, conflicts, unresolved threads, size, and branch — ready to paste into an agent.

An expanded stack's **Stack** header has the same button and right-click item. It copies just that stack's PRs, in merge order (base first).

## Global shortcut

A system-wide hotkey opens the Mainline panel from any app.

- Default: `⇧⌃` plus the ISO section key — the physical key left of `1`, which prints `$` on a Danish layout.
- Turn it on or off, record a new combination, or reset it in **Settings** → **Keyboard**.

The recorder shows the current combination as glyphs, such as `⇧⌃⌘P`.

## Customize the shortcuts

Every in-panel key is rebindable in **Settings** → **Keyboard**.

- Each action records a base key plus an optional modifier set — `⌘`, `⇧`, `⌃`, `⌥`.
- Bare keys are allowed, so most actions are a single keystroke.
- Mainline flags a clash when two actions share the same key and modifier set. `E` and `⌘E` are not a clash; two `⌘E` bindings are.
- **Reset All** restores the factory bindings.

New default bindings favor left-hand keys, so you can triage one-handed while your other hand stays on the trackpad.
`J`/`K` navigation and the mnemonic `M`/`N` keys are deliberate exceptions.
