#!/usr/bin/env bash
# Installs the Mainline session-capture plugin as a personal Amp plugin, so it fires for
# every repo you work in (not just one project).
#
# Usage: hooks/amp/install-amp-plugin.sh
#
# Idempotent: safe to re-run (just overwrites its own copy of the plugin file; never
# touches any other file in ~/.config/amp/plugins/). After installing, run
# "plugins: reload" from Amp's command palette (or restart Amp) to pick it up.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_PLUGIN="$SCRIPT_DIR/mainline-session-capture.ts"

PLUGINS_DIR="$HOME/.config/amp/plugins"
mkdir -p "$PLUGINS_DIR"
cp "$SOURCE_PLUGIN" "$PLUGINS_DIR/mainline-session-capture.ts"

echo "Installed the plugin to $PLUGINS_DIR/mainline-session-capture.ts"
echo
echo "Run \"plugins: reload\" from Amp's command palette (or restart Amp) to pick it up."
echo "New PRs you create with 'gh pr create' from an Amp thread now record that thread's"
echo "id in ~/.config/mainline/sessions.json, for Mainline's Run Prompt picker to offer"
echo "\"Continue session\" on."
