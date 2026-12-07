#!/usr/bin/env bash
# Send review comments to the agent and clear them.
#   send.sh               herdr action (Ctrl+T s) from a focused tuicr review pane
#   send.sh --repo ROOT   from nvim (require("herdr_tuicr").send()): the review for that git root
# Sends tuicr session comments + nvim pending comments, pastes them into the agent's
# input (not submitted), clears both, then focuses the agent. tuicr stays open.
herdr="${HERDR_BIN_PATH:-herdr}"
state="${XDG_STATE_HOME:-$HOME/.local/state}/herdr-tuicr-nvim"
notify() { "$herdr" notification show "$1" ${2:+--body "$2"} >/dev/null 2>&1; }

agent="" errfile="" root=""
if [ "${1:-}" = "--repo" ]; then
  root="$2"
  # newest review pane registered for this repo
  for f in $(ls -t "$state"/*:* 2>/dev/null); do
    r=$(. "$f"; printf '%s' "$root")
    if [ "$r" = "$2" ]; then . "$f"; break; fi
  done
  root="$2"
  # no review pane: the agent in the caller's tab
  [ -n "$agent" ] || agent=$("$herdr" agent list 2>/dev/null | jq -r --arg t "${HERDR_TAB_ID:-}" '[.result.agents[] | select(.tab_id==$t)][0].pane_id // empty')
else
  pane=$(printf '%s' "$HERDR_PLUGIN_CONTEXT_JSON" | jq -r '.focused_pane_id')
  [ -f "$state/$pane" ] || { notify "herdr-tuicr-nvim" "Focus a tuicr review pane first (Ctrl+T r opens one)"; exit 1; }
  . "$state/$pane" # sets: agent, errfile, root
fi
[ -n "$agent" ] || { notify "herdr-tuicr-nvim" "No agent pane found"; exit 1; }

# tuicr session: the one the review pane opened, else the newest for this repo
slug=""; [ -n "$errfile" ] && slug=$(sed -n 's/^tuicr-session: //p' "$errfile" 2>/dev/null | tail -1)
sessions=$(tuicr review list --repo "$root" 2>/dev/null || echo '[]')
file=$(printf '%s' "$sessions" | jq -r --arg s "$slug" '([.[] | select(.slug==$s)][0] // (sort_by(.updated_at) | last)) .path // empty')
tc='[]'; [ -n "$file" ] && tc=$(tuicr review comments --session "$file" 2>/dev/null || echo '[]')
pending="$state/pending/$(printf '%s' "$root" | sha256sum | cut -c1-16).json"
pc='[]'; [ -f "$pending" ] && pc=$(cat "$pending")

all=$(jq -n --argjson a "$tc" --argjson b "$pc" '$a + $b')
n=$(printf '%s' "$all" | jq 'length')
[ "${n:-0}" -gt 0 ] || { notify "herdr-tuicr-nvim" "No comments to send"; exit 0; }

body=$(printf '%s' "$all" | jq -r '
  "I reviewed your code and have the following comments. Please address them.\n",
  (to_entries[] | "\(.key + 1). `\(.value.location)` - " +
    (if (.value.comment_type // "none") != "none" then "**[\(.value.comment_type | ascii_upcase)]** " else "" end) +
    .value.content)')
# bracketed paste so newlines don't submit the prompt
if "$herdr" pane send-text "$agent" $'\e[200~'"$body"$'\e[201~' >/dev/null; then
  [ -n "$file" ] && tuicr review clearc --session "$file" >/dev/null
  rm -f "$pending"
  notify "herdr-tuicr-nvim" "Sent $n comment(s) to the agent"
  "$herdr" agent focus "$agent" >/dev/null 2>&1 # jump to the agent, like reviewr
else
  notify "herdr-tuicr-nvim" "Could not send. Comments are kept."
  exit 1
fi
