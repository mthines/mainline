# Agents: prompts and comments

Mainline can hand a PR to an AI agent, or ping the automation your repo already has, without you leaving the menu bar.
There are two tools, both driven by plain Markdown files you own:

- **Prompt templates** start an agent session (Claude Code in a terminal, or Agent0 in the browser) about a PR.
- **Comment templates** post a canned comment on a PR, which starts whatever your repo runs on that comment, such as an agent run or a bot command.

Both open the same kind of picker: type to filter, ↑/↓ to choose, ↵ to go.

## Prompt templates

Press `A` on a PR, or right-click → **Run Prompt**.
Mainline fills a template with the PR's facts and starts the session for you.

- **Where they live:** `~/.config/mainline/prompts/*.md`; hooks are in `~/.config/mainline/hooks/*.md`. One file per template, with a short header and the prompt as the body.
- **Starters:** Resolve merge conflicts, Fix failing CI, Address review feedback, Review PR, Analyse telemetry and Verify preview.
- **Suggested first:** a template's `when:` line (for example `authored+ci-failing`) floats it to the top when the PR is in that state, marked with a star.
- **Placeholders:** `{{pr.url}}`, `{{pr.number}}`, `{{pr.title}}`, `{{pr.repo}}`, `{{pr.owner}}`, `{{pr.branch}}`, `{{pr.base}}` and `{{pr.author}}`.
- **Harnesses:** a template names the tool that runs it. Several can be listed, and ←/→ in the picker switches between them. Harness commands, repo paths and the checkout step live in `~/.config/mainline/config.json`.
- **Model:** add `model: haiku` (or `sonnet`, `opus`, or a full model ID) to run one template on that model; templates without it use the harness's default. Amp takes `provider/name` such as `openai/gpt-6-astra` (`amp models` lists them), so a template can run on GPT or Claude there. A template offered on several harnesses can name one model per harness, `model: claude=haiku, amp=openai/gpt-6-astra`; a bare value is the fallback for harnesses without their own entry. `name=` is a harness entry only when `name` is one of the template's harnesses, so a model ID that itself contains `=` still works; a model ID cannot contain `,`. The value fills `{{model}}` in the harness's `modelCommand` in `config.json` (the defaults are `claude --model {{model}} {{prompt}}` and `printf '%s\n' {{prompt}} | amp --mode {{model}}` (`printf` rather than `echo`, which would expand `\n` and `\t` in the prompt); an older `config.json` gets it added automatically while the Claude or Amp `command` is still the default (an Amp config written before this keeps its `echo` command, which expands `\n` and `\t` in the prompt; switch it to `printf '%s\n' {{prompt}} | amp` to avoid that); if you customised `command`, add your own `modelCommand` with your flags, since a model launch runs it instead of `command`). A harness with no `modelCommand` (Agent0) ignores `model:`, and **Continue session** keeps the session's own model. Hooks use `model:` too.
- **Stacks and sections:** run a prompt on a whole stack, or hover a section header and press `A` to run it on every PR in the group.
- **Free text:** type something that matches no template and Mainline asks your default harness about that PR directly.

See [Settings → Prompts](./settings.md#prompts) for the full list of options.

## Hooks

A prompt template with an `on:` line also runs by itself when a PR changes state, for example `on: ci-failed, approved`.
- **Triggers:** approved, changes-requested, ci-failed, ci-passed, conflict, ready-to-merge, new-comment, review-requested, ready-for-review, merged, closed.
- **Scope:** `scope:` limits the hook to repos (`owner/repo`, `owner/*`, `*`). `role:` is `authored` (default, your own PRs), `reviewing` or `any`. `when:` adds a PR-state guard.
- **Your own comments and a run limit:** `new-comment` ignores comments and reviews you wrote yourself, so an agent that comments back as you cannot start itself again. `self: true` lets your own comments and reviews start the hook (bot comments stay ignored). `max-runs: N` starts the hook at most N times per PR or issue, counted across launches and kept in `~/.config/mainline/hook-runs.json` (the limit is checked again when the countdown ends, and a start you cancel does not count; raise or remove the number to start again). Settings warns about `self: true` without `max-runs` and suggests 3. A hook over its limit is recorded as `skipped` with reason `max_runs`.
- **Safety:** a notification with a Cancel button counts down before each launch (10s by default). Hooks are held when notifications are off, never fire for your own comments (unless the hook sets `self: true`), and run at most once per PR and trigger every 30 minutes and 10 times an hour. A hook never runs the checkout step.
- **Editing hooks in Settings:** each hook gets an on/off switch, a one-line sentence and **Edit…**, which opens a sheet for the triggers, which PRs, repos, an "only when" guard, harness, priority and the prompt. A switched-off hook writes `enabled: false`, keeps its settings and stays in the list; no `enabled:` line means on. Saving from Settings changes only the lines it edits, so your own `#` comments and extra keys stay in the file. **Open in Editor** is still in the sheet. A hook runs one prompt for every trigger you tick, and watches one `check:` name.
- **One named check:** `on: check-failed` or `on: check-passed` plus `check: <name>` fires when that one GitHub Actions job (or commit status such as Vercel's) changes, instead of the whole CI rollup. `check:` holds one name, matched case-insensitively and exactly; `*` matches any run of characters (`build*`). The name goes in its own line because matrix names such as `build (ubuntu, 20)` contain commas. Failed means failure, timed out, startup failure or action required; cancelled and skipped do not count. The first poll after an upgrade, or a check beyond the first 50 on a PR, never fires; a check that fails again after a push does. `role:`, `scope:`, `when:`, the countdown and the throttle (per hook, check and PR) work as above. Settings → Prompts → Hooks warns about a check hook with no `check:`. Mainline only asks GitHub for per-check data while a check hook exists.
- **Issues:** add `for: issues` and the hook fires on issue changes instead of PR ones, with `{{issue.*}}` in its prompt. `for: both` fires on either, but only where its prompt can be filled: a `{{pr.*}}` prompt fires on PRs only, an `{{issue.*}}` prompt on issues only (Settings → Prompts → Hooks warns). Issue triggers: new-issue, assigned, mentioned, new-comment, closed. `role: authored` means you opened the issue; set `role: any` to fire on other people's issues (needed for new-issue, assigned and mentioned). `when:` is PR-only, so an issue hook with one never fires. A hook never fires on the first poll after launch, and muted issues fire nothing.

## Comment templates

Press `W` on a PR, or right-click → **Comment**.
Pick a canned comment and Mainline posts it on the PR.
Use it for things like `/aw-verify` or `/beta` that kick off a run, so you stop retyping them on every PR.

- **Where they live:** `~/.config/mainline/comments/*.md`.
- **Scoped per org or repo:** `scope:` takes `owner/repo`, `owner/*` or `*`, comma-separated. Leave it out to offer a comment everywhere. A PR only sees the comments that match its repo.
- **Preview first:** the picker shows the full text before you post. The right-click menu asks first.
- **One PR at a time:** a comment is never posted on a whole stack or section.
- **Needs write actions:** turn on **Enable write actions** in Settings → GitHub.

```
---
name: Beta release
scope: acme/*
---
/beta
```

See [Settings → Comments](./settings.md#comments) for `when:`, `priority:` and the placeholders.

## Session reuse

When a PR is opened from a Claude Code session or an Amp thread, Mainline can continue
that same session the next time you run a prompt on it, instead of always starting a
fresh one.

- **Open without prompting:** focus a PR and press **D**, or right-click → **Open Agent Session**,
  to view its existing Amp thread or Agent0 chat. No prompt is sent and no session is created.
  This uses the same session-reuse settings and discovery priority as Continue session.
  If no session is found, Mainline explains that; terminal-only Claude Code sessions still
  use **A** to continue. Rebind the action in Settings → Keyboard. Draft visibility moves
  to **Shift+D** by default; custom bindings are preserved, and an occupied default stays unbound.
- **On by default:** the `session-reuse` flag defaults to on for everyone (a developer override
  in Settings → Experiments can still turn it off), and **Offer "Continue session" when one was
  recorded** in Settings → Prompts is on too. Off, Mainline behaves exactly as it always has.
- **Finding the session, for Amp:** Mainline searches for threads you own with
  `amp threads search "author:me pr:<number> repo:github.com/<owner>/<repo>"` and picks the
  most recently updated match. Amp links threads to PRs even when they run in a cloud orb.
  The overview warms the cache for open PRs in **Your PRs**. Review PRs are checked when you
  open the prompt picker. Matches are fresh for five minutes and misses for one minute.
  A lookup can refresh an older match in the background while you see the existing **Continue**
  chip. If Amp is unavailable, the picker can still use the local capture-hook entry.
- **Finding the session, for Agent0:** a PR Agent0 opened ends with `🤖 Opened by
  [Agent0](https://app.dash0.com/goto/agent0?thread_id=<uuid>&…)`. Mainline reads that link from the
  PR description (`Agent0ThreadLookup`, last link wins, production host and a UUID only) and
  **Continue** reopens the thread through the `agent0` harness's `resumeCommand`. While the panel
  is open, one batched request reads the descriptions of open PRs in **Your PRs**; an entry is
  keyed by the PR's `updatedAt`, so nothing is re-read until the PR changes. A linked Amp thread
  wins over an Agent0 link, which wins over the local registry.
- **Finding the session, for Claude Code:** a Claude Code session only ever exists on the
  machine it ran on, and Amp has no way to look one up, so Claude Code still relies
  entirely on the local capture hook: a small hook you install once into Claude Code
  detects `gh pr create` in a shell command, parses the PR it opened, and records which
  session created it, into `~/.config/mainline/sessions.json`
  (`owner/repo#number` → agent + session ID; nothing is ever written into the PR itself —
  no comment, no body edit). The same local registry also serves as Amp's fallback when
  the live thread lookup can't answer. Settings → Prompts → **Session reuse** has an
  **Install** / **Uninstall** button per agent — Mainline carries both hook files itself,
  so this works with no repo checkout — with a status (installed / not installed /
  outdated) and any error shown inline; after installing the Amp plugin, run
  **`plugins: reload`** in Amp to pick it up. Installing the Amp hook is optional: most
  people only need it if the live lookup is unavailable (no network, `amp` not installed
  or signed in on this Mac). See [`hooks/README.md`](../hooks/README.md) for the two shell
  installers this mirrors, and how to set them up by hand instead. Support is Claude Code
  and Amp only.
- **Resume:** the Run Prompt picker (`A`, or right-click → Run Prompt) shows an extra
  **Continue session** option at the top when a PR has a resumable session from either
  source, preselected over starting fresh. Picking any other harness still starts a fresh
  session, as before. Resuming runs `claude --resume <id>` for Claude Code, or `amp
  threads continue <id>` for Amp (both configurable in `config.json`, like any other
  harness — see `resumeCommand` below). If the recorded harness is gone, disabled, or has
  no working resume command, "Continue session" simply isn't offered, and the picker
  behaves as if there were no recorded session.
- **`resumeCommand`:** a harness in `config.json` can set `resumeCommand` alongside
  `command`/`url`, with `{{session}}` for the recorded session or thread ID (in addition
  to the usual `{{pr.*}}` and `{{prompt}}` placeholders). The harness's own key (`claude`,
  `amp`, …) is also what the capture hooks record as the session's agent, and what the
  live Amp lookup resumes with — rename a harness and resume stops finding it until you
  rename it back or add a second entry under the new key.

## Set up your own

1. Open **Settings → Prompts** or **Settings → Comments** and click **New**, or drop a `.md` file into the folder.
2. Edits made in an editor are picked up within a couple of seconds.
3. Rebind the keys in **Settings → Keyboard** if `A` or `W` clash with your habits.
