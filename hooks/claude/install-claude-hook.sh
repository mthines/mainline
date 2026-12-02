#!/usr/bin/env bash
# Installs the Mainline session-capture PostToolUse hook into Claude Code.
#
# Usage:
#   hooks/claude/install-claude-hook.sh            # user-level: ~/.claude/settings.json (every project)
#   hooks/claude/install-claude-hook.sh --project   # project-level: .claude/settings.json (this repo only)
#
# Idempotent: safe to re-run. Copies pr-capture-hook.py to ~/.claude/hooks/, then merges
# the PostToolUse/Bash entry into the target settings.json without disturbing any other
# hooks already configured there. Requires python3; uses jq to edit JSON when available,
# otherwise prints the snippet to add by hand so an existing "hooks" key is never
# overwritten blindly.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_HOOK="$SCRIPT_DIR/pr-capture-hook.py"

TARGET_SETTINGS="$HOME/.claude/settings.json"
HOOKS_DIR="$HOME/.claude/hooks"
if [[ "${1:-}" == "--project" ]]; then
  TARGET_SETTINGS=".claude/settings.json"
  HOOKS_DIR=".claude/hooks"
fi

mkdir -p "$HOOKS_DIR"
cp "$SOURCE_HOOK" "$HOOKS_DIR/mainline-pr-capture-hook.py"
chmod +x "$HOOKS_DIR/mainline-pr-capture-hook.py"
INSTALLED_HOOK="$(cd "$HOOKS_DIR" && pwd)/mainline-pr-capture-hook.py"

mkdir -p "$(dirname "$TARGET_SETTINGS")"
if [[ ! -f "$TARGET_SETTINGS" ]]; then
  echo '{}' > "$TARGET_SETTINGS"
fi

COMMAND="python3 \"$INSTALLED_HOOK\""

if command -v jq >/dev/null 2>&1; then
  TMP="$(mktemp)"
  jq --arg cmd "$COMMAND" '
    .hooks //= {} |
    .hooks.PostToolUse //= [] |
    # Drop any earlier entry this installer added (same command), then add the current one,
    # so re-running never duplicates it; every OTHER PostToolUse matcher/hook is untouched.
    .hooks.PostToolUse = (
      [.hooks.PostToolUse[] | select((.hooks // []) | map(.command) | index($cmd) | not)]
      + [{matcher: "Bash", hooks: [{type: "command", command: $cmd}]}]
    )
  ' "$TARGET_SETTINGS" > "$TMP" && mv "$TMP" "$TARGET_SETTINGS"
  echo "Installed the hook script to $INSTALLED_HOOK"
  echo "Updated $TARGET_SETTINGS (hooks.PostToolUse, matcher \"Bash\")."
else
  echo "Installed the hook script to $INSTALLED_HOOK"
  echo
  echo "jq is not installed, so $TARGET_SETTINGS was not edited automatically."
  echo "Add this to its \"hooks\" object (merge with any \"hooks\" key already there —"
  echo "never replace the whole object):"
  echo
  cat <<JSON
  "hooks": {
    "PostToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": "$COMMAND" }
        ]
      }
    ]
  }
JSON
fi

echo
echo "Done. New PRs you create with 'gh pr create' from a Claude Code session now record"
echo "that session in ~/.config/mainline/sessions.json, for Mainline's Run Prompt picker"
echo "to offer \"Continue session\" on."
