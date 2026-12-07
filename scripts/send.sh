#!/usr/bin/env bash
# Send the comments of a review to an agent and clear them.
#   send.sh                         herdr action (Ctrl+T s) from a focused tuicr review pane
#   send.sh [--session PATH]... [--root ROOT] [--agent PANE_ID]
#                                   from nvim, review.sh (ZZ) or the agent picker
# A review is tuicr's session (changed files) plus nvim's free comments: the all-files
# session of the same repo (added for --root, or the focused pane's repo).
# The agent: --agent, else the one remembered for the review, else the only agent in the
# workspace, else a picker popup (which calls this script again with --agent).
# Pastes the comments into the agent's input (not submitted), clears them, remembers the
# agent, and focuses the agent. tuicr stays open.
herdr="${HERDR_BIN_PATH:-herdr}"
state="${XDG_STATE_HOME:-$HOME/.local/state}/herdr-tuicr-nvim"
notify() { "$herdr" notification show "herdr-tuicr-nvim" --body "$1" >/dev/null 2>&1; }
get() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -1; } # get <state file> <key>

files=() root="" agent="" pane="${HERDR_PANE_ID:-}"
if [ $# -eq 0 ]; then
  pane=$(printf '%s' "$HERDR_PLUGIN_CONTEXT_JSON" | jq -r '.focused_pane_id')
  [ -f "$state/$pane" ] || { notify "Not a connected review — open one with Ctrl+T r"; exit 1; }
  root=$(get "$state/$pane" root)
  agent=$(get "$state/$pane" agent)
  slug=$(sed -n 's/^tuicr-session: //p' "$(get "$state/$pane" errfile)" 2>/dev/null | tail -1)
  files+=("$(tuicr review list --repo "$root" 2>/dev/null | jq -r --arg s "$slug" '[.[] | select(.slug==$s)][0].path // empty')")
fi
while [ $# -gt 0 ]; do
  case "$1" in
    --session) files+=("$2"); shift 2 ;;
    --root) root="$2"; shift 2 ;;
    --agent) agent="$2"; shift 2 ;;
    *) shift ;;
  esac
done
# nvim's free comments: the repo's all-files session (kept after its tuicr closed)
if [ -n "$root" ]; then
  mapfile -t -O "${#files[@]}" files < <(tuicr review list --repo "$root" 2>/dev/null |
    jq -r '.[] | select(.slug | endswith("/pristine")) | .path')
fi
mapfile -t files < <(printf '%s\n' "${files[@]}" | awk 'NF && !seen[$0]++' | while read -r f; do [ -f "$f" ] && echo "$f"; done)
[ ${#files[@]} -gt 0 ] || { notify "No tuicr review session found"; exit 1; }

all='[]'
for f in "${files[@]}"; do
  c=$(tuicr review comments --session "$f" 2>/dev/null || echo '[]')
  all=$(jq -n --argjson a "$all" --argjson b "$c" '$a + $b')
done
n=$(printf '%s' "$all" | jq 'length')
[ "${n:-0}" -gt 0 ] || { notify "No comments to send"; exit 0; }

# --- which agent -------------------------------------------------------------------
agents=$("$herdr" agent list 2>/dev/null || echo '{}')
alive() { [ -n "$1" ] && printf '%s' "$agents" | jq -e --arg p "$1" 'any(.result.agents[]?; .pane_id==$p)' >/dev/null; }
alive "$agent" || agent=""
if [ -z "$agent" ]; then
  for f in "${files[@]}"; do
    a=$(cat "$state/agent/$(basename "$f")" 2>/dev/null)
    alive "$a" && { agent="$a"; break; }
  done
fi
if [ -z "$agent" ]; then
  ws=$("$herdr" pane get "$pane" 2>/dev/null | jq -r '.result.pane.workspace_id // empty')
  mapfile -t found < <(printf '%s' "$agents" | jq -r --arg w "$ws" '.result.agents[]? | select($w == "" or .workspace_id==$w) | .pane_id')
  if [ ${#found[@]} -eq 0 ]; then
    notify "No agent found in this workspace"; exit 1
  elif [ ${#found[@]} -eq 1 ]; then
    agent="${found[0]}"
  else
    # several agents: ask once in a popup; it runs this script again with --agent
    exec "$herdr" plugin pane open --plugin herdr-tuicr-nvim --entrypoint agent --placement popup --focus \
      --env "REVIEW_SESSIONS=$(IFS=:; printf '%s' "${files[*]}")" --env "REVIEW_WORKSPACE=$ws"
  fi
fi

# --- send --------------------------------------------------------------------------
body=$(printf '%s' "$all" | jq -r '
  "I reviewed your code and have the following comments. Please address them.\n",
  (to_entries[] | "\(.key + 1). `\(.value.location)` - " +
    (if (.value.comment_type // "none") != "none" then "**[\(.value.comment_type | ascii_upcase)]** " else "" end) +
    .value.content)')
# bracketed paste so newlines don't submit the prompt
if "$herdr" pane send-text "$agent" $'\e[200~'"$body"$'\e[201~' >/dev/null; then
  mkdir -p "$state/agent"
  for f in "${files[@]}"; do
    tuicr review clearc --session "$f" >/dev/null
    printf '%s\n' "$agent" >"$state/agent/$(basename "$f")"
  done
  notify "Sent $n comment(s) to the agent"
  "$herdr" agent focus "$agent" >/dev/null 2>&1 # jump to the agent
else
  notify "Could not send. Comments are kept."
  exit 1
fi
