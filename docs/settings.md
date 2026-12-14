# Settings reference

Every setting Mainline exposes, grouped by its pane in the Settings window.
Open Settings from the panel or with the standard `⌘,` shortcut.

The panes are **GitHub**, **Notifications**, **Inbox**, **Menu Bar**, **Appearance**, **Keyboard**, **Prompts**, **Privacy**, **Help**, and **Experiments**.

## GitHub

Token, queries, polling, and write actions.

| Setting               | Default                            | Notes                                                    |
| --------------------- | ---------------------------------- | ------------------------------------------------------- |
| GitHub token          | —                                  | Stored in the Keychain. Paste it or import from `gh`.   |
| Author query          | `is:open is:pr author:@me`         | PRs you opened.                                          |
| Reviewer query        | `is:open is:pr review-requested:@me` | PRs that request your review.                          |
| Poll interval         | 30 s                               | Range 30–3600 s. Applies while the panel is open; closed, polling slows to at least 60 s. Merged/closed PRs refresh about every 2½ min either way. |
| Enable write actions  | Off                                | Gates approve, merge, request changes, mark ready / convert to draft, and close / reopen. |
| Merge method          | Auto                               | Auto, squash, merge commit, or rebase. See [Write actions](./actions.md). |
| Open target           | GitHub                             | GitHub or Linear. See [Integrations](./integrations.md). |
| Linear repo filter    | Empty (all repos)                  | Allow-list of `owner` or `owner/repo` entries.          |
| Default snooze duration | 1 day                            | Used by the `S` key.                                     |

## Notifications

Which events notify you, and how loudly.
See [Notifications](./notifications.md) for the full model.

| Setting               | Default | Notes                                              |
| --------------------- | ------- | ------------------------------------------------- |
| New PR                | On      | Fires when a new PR matches a query.              |
| Ready for review      | On      | Draft becomes ready, or you're added as reviewer. |
| CI status changed     | On      | CI passes or fails.                               |
| New review or comment | On      | A review or comment lands.                         |
| Only human comments   | On      | Ignores bot and app comments.                     |
| Attention level       | Per event | Notify or quiet, set per event.                 |

## Inbox

The four mute rules and the review-focus allow-list.
See [Filtering the Inbox](./filtering.md).

| Setting          | Default                          | Notes                                            |
| ---------------- | ------------------------------- | ----------------------------------------------- |
| Mute patterns    | `chore(deps)*`, `build(deps)*`  | Globs matched against title and branch.         |
| Mute bot authors | On                              | Demotes dependabot, renovate, and `[bot]` logins. |
| Mute labels      | Empty                           | Label names that demote a PR.                    |
| Focus authors    | Empty                           | Allow-list of author logins for review.          |
| Focus teams      | Empty                           | Allow-list of team slugs for review.             |

## Menu Bar

What the badge counts and whether it follows the scope filter.
See [The panel → Menu bar badge](./the-panel.md#menu-bar-badge).

| Setting                     | Default    | Notes                                              |
| --------------------------- | ---------- | ------------------------------------------------- |
| Badge metric                | Total Open | Total Open, Needs attention, Failing CI, Review Requests, or Unread. |
| Badge follows scope         | On         | Off keeps the badge counting everything.          |

## Appearance

Density, drafts, panel size, and how see-through the panel is.
See [The panel](./the-panel.md).

| Setting                | Default | Notes                                                    |
| ---------------------- | ------- | ------------------------------------------------------- |
| Background opacity     | Translucent | Slide toward Solid to paint an opaque background behind the panel. Translucent keeps the system's frosted-glass material, which can be hard to read over a text-heavy window or a busy wallpaper. |
| Compact rows           | On      | Off uses a taller two-line row.                          |
| Show drafts            | On      | Include drafts in the list and counts. `D` toggles it.  |
| Split drafts           | Off     | Give shown drafts their own group.                       |
| Conflicts need a human | Off     | Route merge conflicts into Needs attention.             |
| Minimum panel height   | 600     | The panel never shrinks below this.                     |
| Maximum panel height   | 1600    | The panel never grows past this, capped to the display. |

## Keyboard

The global shortcut and the in-panel key bindings.
See [Keyboard triage](./keyboard.md).

| Setting            | Default                     | Notes                                            |
| ------------------ | --------------------------- | ----------------------------------------------- |
| Global shortcut    | On, `⇧⌃` + ISO section key  | System-wide hotkey to open the panel.           |
| In-panel bindings  | Factory defaults            | Rebind each action; **Reset All** restores them. |

## Prompts

Start an agent session from a PR: right-click → **Run Prompt**, or press `A`.
Templates are Markdown files in `~/.config/mainline/prompts/`, and hooks (templates with `on:`) in `~/.config/mainline/hooks/` (both folders load as one list; a file that exists in both loads from `prompts/`); one template can list several harnesses (`harness: claude, agent0`, first = default) with optional per-harness prompt text, and ←/→ in the picker switch between them; `model: haiku` (or `sonnet`, `opus`, a full model ID; also a field in the template editor) runs a template on that model through the harness's `modelCommand`, and templates without it use the harness default; harnesses, repo paths and the checkout step live in `~/.config/mainline/config.json`. A web harness's URL can be overridden per repo with `repoUrls` — key is `owner/repo`, `owner/*` for a whole org, or `*`; exact beats org beats `*` (`"owner/repo": { "agent0": "https://app.dash0-dev.com/goto/agent0?org=<id>&auto_submit=true&initial_prompt={{prompt}}" }`) — e.g. dev stack and org for personal repos, prod for Dash0's.

| Setting          | Default | Notes                                                                 |
| ---------------- | ------- | --------------------------------------------------------------------- |
| Terminal         | Auto    | Where CLI harnesses open: Terminal, iTerm, Ghostty, Warp or kitty. kitty opens a tab only with `allow_remote_control socket-only` and `listen_on unix:/tmp/mainline-kitty` in `kitty.conf`; otherwise a new window. |
| Templates        | Starters | Add, edit or delete; a template's `when:` / `priority:` float it to the top for matching PR states. |
| Hooks            | None    | Lists templates with an `on:` line; open one in your editor, **New Hook** creates an inactive starter, **Pause all hooks** and the countdown (0–120s) apply to every hook. See [Hooks](./agents.md#hooks). |
| Harnesses        | Claude, Amp, Agent0 | Enable or disable each and order them; the first enabled one is the default. Every command or URL must contain `{{prompt}}`. |
| Session reuse (flag `session-reuse`) | On | Offer "Continue session" in the Run Prompt picker for a PR with a recorded Claude Code / Amp session, preselected over starting fresh. See [Session reuse](./agents.md#session-reuse). |
| Session reuse → Install/Uninstall | Not installed | One-click install for the Claude Code and Amp capture hooks, bundled in the app (no checkout needed): a status per agent (installed / not installed / outdated), an Install or Update button, Uninstall once installed, and errors shown inline. Installing the Amp plugin asks you to run `plugins: reload` in Amp. |

## Comments

Post a canned comment on a PR: right-click → **Comment**, or press `W` (needs **Enable write actions**).
Use it to start a comment-triggered automation, such as an agent run that reacts to `@agent0 fix CI`.
Comments are Markdown files in `~/.config/mainline/comments/`, one per file, with frontmatter and the text as the body:

```
---
name: Fix failing CI
scope: acme/*, me/side-project
when: authored+ci-failing
---
@agent0 fix the failing checks on {{pr.url}}
```

`scope:` limits where a comment is offered (`owner/repo`, `owner/*` or `*`, comma-separated; empty = every repo), so each org keeps its own set. `when:` / `priority:` float a comment to the top for matching PR states, like prompt templates. In the picker, type to filter, ↑/↓ to choose, ↵ to post; text you type that matches nothing can be posted as typed. The picker previews the exact text before you post.

## Privacy

Anonymous telemetry, off by default.
See [Telemetry](./telemetry.md).

| Setting                    | Default | Notes                                    |
| -------------------------- | ------- | --------------------------------------- |
| Share anonymous usage data | Off     | Opt-in. No PR content ever leaves the app. |

## Help

A read-only FAQ.
It explains how Mainline decides which group a PR lands in.
The same logic is documented in [The panel](./the-panel.md).

## Experiments

Lists every registered feature flag, the variant it currently resolves to and why, and a per-flag override picker. The pane is visible to everyone. You can turn an experiment on, but use it with care: these are experimental features and might break Mainline. An override only affects this Mac, and **Reset All Overrides** puts every flag back to its default. See [Feature flags](./feature-flags.md).

## Where settings are stored

Non-secret settings live in macOS `UserDefaults` under the `com.mainline.github-pr-notifier` bundle.
Your GitHub token is the one exception — it's stored in the Keychain, never in `UserDefaults`.
For the full list of `UserDefaults` keys and their types, see [`../CLAUDE.md`](../CLAUDE.md#userdefaults-keys).

## Issues

The Issues tab follows GitHub issues. Pick a level per organization or repository in Settings → Issues (or right-click a repo chip): **All issues**, **Only mine** (default for organizations; issues you opened, are assigned, mentioned in, or replied to), or **Off**. Repositories under your own GitHub account default to **All issues**; turn that off with "Watch all issues on my own repositories" in the same pane.

**Show new issues in Inbox** (on by default) adds new issues from All-issues repos (unanswered, unassigned, and opened within the last 3 days; older ones count as backlog and stay in the Issues tab) to the Inbox's issue group, which shows up to three rows and a "+N more" link to the rest. With it off, new issues stay out of the Inbox and a single "N new issues → Issues tab" line links to them. Assigned issues, mentions, and replies always appear in the Inbox. The first complete poll only records a baseline and sends no notifications.
