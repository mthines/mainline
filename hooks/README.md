# Session-capture hooks

Record which Claude Code session or Amp thread opened a PR, so Mainline can offer
**Continue session** in its Run Prompt picker instead of always starting fresh. See
[`docs/agents.md`](../docs/agents.md) § Session reuse for how Mainline uses what these hooks
write, and what they don't do (they never touch the PR itself — the registry is a local
file only).

Both hooks write the same file, `~/.config/mainline/sessions.json`, keyed by
`owner/repo#number` (lowercased), with the recorded agent (`claude` or `amp`) and session
ID. Both write it atomically (temp file + rename), so they can run concurrently without
corrupting it.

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

## Amp

```bash
hooks/amp/install-amp-plugin.sh
```

This copies `mainline-session-capture.ts` to `~/.config/amp/plugins/` as a **personal**
plugin (so it runs for every repo you work in, not just one project). Run
**`plugins: reload`** from Amp's command palette (or restart Amp) afterward to pick it up.

The plugin listens for a `tool.result` event whose shell command contained `gh pr create`
and succeeded, extracts the PR URL from the tool's output, and records the current
thread's ID. It's a quiet background capture: no UI, no messages in the thread transcript.

## Uninstalling

- Claude Code: remove the `PostToolUse` entry whose command points at
  `mainline-pr-capture-hook.py` from your `settings.json`, and delete the copied script.
- Amp: delete `~/.config/amp/plugins/mainline-session-capture.ts`, then `plugins: reload`.

Either way, `~/.config/mainline/sessions.json` is left alone — delete it yourself if you
want to clear every recorded session.
