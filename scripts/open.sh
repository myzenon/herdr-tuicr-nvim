#!/bin/sh
# herdr action: ask for the folder in a popup, beside the focused pane (usually Claude).
set -eu
herdr="${HERDR_BIN_PATH:-herdr}"
command -v jq >/dev/null || { "$herdr" notification show herdr-tuicr-nvim --body "jq is not installed"; exit 1; }
agent=$(printf '%s' "$HERDR_PLUGIN_CONTEXT_JSON" | jq -r '.focused_pane_id')
# live folder of the focused pane, else its launch folder
cwd=$("$herdr" pane get "$agent" 2>/dev/null | jq -r '.result.pane.foreground_cwd // .result.pane.cwd // empty' || true)
[ -n "$cwd" ] || cwd=$(printf '%s' "$HERDR_PLUGIN_CONTEXT_JSON" | jq -r '.focused_pane_cwd')
exec "$herdr" plugin pane open --plugin herdr-tuicr-nvim --entrypoint ask --placement popup --focus \
  --cwd "$cwd" --env "REVIEW_AGENT=$agent" --env "REVIEW_CWD=$cwd"
