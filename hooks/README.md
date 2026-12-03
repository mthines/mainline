# Session-capture hooks

Record which Claude Code session or Amp thread opened a PR, so Mainline can offer
**Continue session** in its Run Prompt picker instead of always starting fresh. See
[`docs/agents.md`](../docs/agents.md) § Session reuse for how Mainline uses what these hooks
write, and what they don't do (they never touch the PR itself — the registry is a local
file only).

**Amp no longer needs this hook for "Continue session" to work.** Mainline now asks Amp
directly which thread opened or is working a PR (`amp threads search "pr:<n>
repo:github.com/<owner>/<repo>"`), which finds a thread whatever machine it ran on — including a cloud
orb, where this plugin never runs because the orb's disk isn't this Mac's. That live lookup
is the primary source for Amp; the Amp hook below is now only a **fallback**, used when the
lookup can't answer (`amp` isn't installed or signed in on this Mac, you're offline, or Amp
genuinely has no thread linked to the PR). Most people can skip installing it. **Claude
Code has no such lookup** — a Claude Code session is never visible to Amp — so its hook is
still the only way "Continue session" works for Claude Code.

Both hooks write the same file, `~/.config/mainline/sessions.json`, keyed by
`owner/repo#number` (lowercased), with the recorded agent (`claude` or `amp`) and session
ID. Both write it atomically (temp file + rename), so they can run concurrently without
corrupting it.

**One-click install:** Mainline carries its own copy of both hook files, so you don't need
this checkout at all — Settings → Prompts → **Session reuse** (behind feature flag
`session-reuse`) has an **Install** / **Uninstall** button per agent, with a status
(installed / not installed / outdated) and any error inline. It does exactly what the shell
installers below do, in Swift. The rest of this file is for installing by hand, or from a
checkout.

## Claude Code

```bash
hooks/claude/install-claude-hook.sh            # user-level: every project (~/.claude/settings.json)
hooks/claude/install-claude-hook.sh --project   # this project only (.claude/settings.json)
```

This copies `pr-capture-hook.py` to `~/.claude/hooks/` (or `.claude/hooks/` for
`--project`) and adds a `PostToolUse` hook on the `Bash` tool to the target
`settings.json`, using `jq` when it's installed so any hooks you already have stay
untouched; without `jq` it prints the exact JSON to merge in by hand.

The hook fires on every Bash call, does nothing unless the command contained
`gh pr create` and its output has a PR URL, and otherwise is a fast, silent no-op. Re-running
the installer is safe — it won't add a duplicate entry.

To install by hand instead, add this under `"hooks"` in `~/.claude/settings.json` (merge
it with whatever's already there — don't replace the whole `"hooks"` object):

```json
{
  "hooks": {
    "PostToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": "python3 \"/path/to/pr-capture-hook.py\"" }
        ]
      }
    ]
  }
}
```

## Amp (optional — a fallback for the live thread lookup)

```bash
hooks/amp/install-amp-plugin.sh
```

This copies `mainline-session-capture.ts` to `~/.config/amp/plugins/` as a **personal**
plugin (so it runs for every repo you work in, not just one project). Run
**`plugins: reload`** from Amp's command palette (or restart Amp) afterward to pick it up.

The plugin listens for a `tool.result` event whose shell command contained `gh pr create`
and succeeded, extracts the PR URL from the tool's output, and records the current
thread's ID. It's a quiet background capture: no UI, no messages in the thread transcript.

Install it only if you want "Continue session" to keep working on an Amp PR when the live
lookup can't answer — for example if this Mac often has no network, or no signed-in `amp`
CLI. The recorded entry is only ever used as a fallback: a live thread link from `amp
threads search` always wins when one is found (see the note above).

## Uninstalling

Settings → Prompts → Session reuse → **Uninstall** does both of these for you. By hand:

- Claude Code: remove the `PostToolUse` entry whose command points at
  `mainline-pr-capture-hook.py` from your `settings.json`, and delete the copied script.
- Amp: delete `~/.config/amp/plugins/mainline-session-capture.ts`, then `plugins: reload`.

Either way, `~/.config/mainline/sessions.json` is left alone — delete it yourself if you
want to clear every recorded session.

## App sandboxing

Mainline carries no App Sandbox entitlement (see `Mainline.entitlements` — the same reason
it can already reach the Keychain, the network, and `gh`), so the Settings installer writes
to `~/.claude` and `~/.config/amp` with plain file APIs, exactly like the shell installers
above. A sandboxed build would need `com.apple.security.temporary-exception.files.home-relative-path.read-write`
entitlements for both paths (or a reinstated sandbox exception), since neither directory is
reachable through a security-scoped bookmark a user picks interactively.
