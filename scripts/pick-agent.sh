#!/usr/bin/env bash
# Popup: pick the agent to send a review to (when the workspace has several), then send.
# The choice is remembered for the review by send.sh.
herdr="${HERDR_BIN_PATH:-herdr}"
command -v fzf >/dev/null || { "$herdr" notification show herdr-tuicr-nvim --body "fzf is not installed (needed to pick an agent)"; exit 1; }
tabs=$("$herdr" tab list 2>/dev/null || echo '{}')
list=$("$herdr" agent list 2>/dev/null | jq -r --arg w "$REVIEW_WORKSPACE" --argjson tabs "$tabs" '
  ($tabs.result.tabs // [] | map({(.tab_id): .label}) | add // {}) as $label
  | .result.agents[]? | select($w == "" or .workspace_id == $w)
  | "\(.pane_id)\t\(.agent)  ·  tab \($label[.tab_id] // .tab_id)  ·  \(.terminal_title_stripped // "")"')
choice=$(printf '%s\n' "$list" | fzf --delimiter='\t' --with-nth=2 --reverse --no-info \
  --prompt='  ' --header='Send review comments to which agent?' --height=100%) || exit 0
args=()
IFS=: read -ra sessions <<<"$REVIEW_SESSIONS" # session files, ":"-separated
for f in "${sessions[@]}"; do args+=(--session "$f"); done
exec bash "$HERDR_PLUGIN_ROOT/scripts/send.sh" "${args[@]}" --agent "${choice%%$'\t'*}"
