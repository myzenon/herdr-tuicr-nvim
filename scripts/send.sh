#!/usr/bin/env bash
# Send the comments of a review to an agent and clear them.
#   send.sh                          herdr action (Ctrl+T s): the focused tuicr review pane
#   send.sh --pane PANE_ID           a tuicr review pane (review.sh on ZZ)
#   send.sh --session PATH... [--root ROOT]
#                                    sessions given by nvim or the agent picker
#   all forms: [--agent PANE_ID]
# A review is tuicr's session (changed files) plus nvim's free comments: the repo's
# all-files session (added for --root, or the review pane's repo).
# The agent: --agent, else the one remembered for the review, else the only agent in the
# workspace, else a picker popup (which calls this script again with --agent).
# Pastes the comments into the agent's input (not submitted), clears them, remembers the
# agent, and focuses the agent. tuicr stays open.
herdr="${HERDR_BIN_PATH:-herdr}"
state="${XDG_STATE_HOME:-$HOME/.local/state}/herdr-tuicr-nvim"
notify() { "$herdr" notification show "herdr-tuicr-nvim" --body "$1" >/dev/null 2>&1; }
get() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -1; } # get <state file> <key>
for tool in jq tuicr; do
  command -v "$tool" >/dev/null || { notify "$tool is not installed"; exit 1; }
done

files=() root="" agent="" pane="${HERDR_PANE_ID:-}" review_pane=""
[ $# -eq 0 ] && review_pane=$(printf '%s' "$HERDR_PLUGIN_CONTEXT_JSON" | jq -r '.focused_pane_id')
while [ $# -gt 0 ]; do
  case "$1" in
    --pane) review_pane="${2-}" ;;
    --session) files+=("${2-}") ;;
    --root) root="${2-}" ;;
    --agent) agent="${2-}" ;;
  esac
  shift; shift || break
done
if [ -n "$review_pane" ]; then
  s="$state/$review_pane"
  [ -f "$s" ] || { notify "Not a connected review — open one with Ctrl+T r"; exit 1; }
  pane="$review_pane" root=$(get "$s" root)
  [ -n "$agent" ] || agent=$(get "$s" agent)
  slug=$(sed -n 's/^tuicr-session: //p' "$(get "$s" errfile)" 2>/dev/null | tail -1)
  files+=("$(tuicr review list --repo "$root" 2>/dev/null | jq -r --arg s "$slug" '[.[] | select(.slug==$s)][0].path // empty')")
fi
# nvim's free comments: the repo's all-files session (kept after its tuicr closed)
if [ -n "$root" ]; then
  mapfile -t -O "${#files[@]}" files < <(tuicr review list --repo "$root" 2>/dev/null |
    jq -r '.[] | select(.slug | endswith("/pristine")) | .path')
fi
mapfile -t files < <(printf '%s\n' "${files[@]}" | awk 'NF && !seen[$0]++' | while IFS= read -r f; do [ -f "$f" ] && printf '%s\n' "$f"; done)
[ ${#files[@]} -gt 0 ] || { notify "No tuicr review session found"; exit 1; }

comments=$(for f in "${files[@]}"; do tuicr review comments --session "$f" 2>/dev/null; done | jq -s 'map(arrays) | add // []') ||
  { notify "Could not read the review comments"; exit 1; }
n=$(printf '%s' "$comments" | jq 'length')
[ "$n" -gt 0 ] || { notify "No comments to send"; exit 0; }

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
# control characters are dropped so a comment can't end the paste or submit the prompt
body=$(printf '%s' "$comments" | jq -r '
  def clean: gsub("[\u0000-\u0008\u000b-\u001f\u007f]"; "");
  "I reviewed your code and have the following comments. Please address them.\n",
  (to_entries[] | "\(.key + 1). `\(.value.location | clean)` - " +
    (if (.value.comment_type // "none") != "none" then "**[\(.value.comment_type | ascii_upcase)]** " else "" end) +
    (.value.content // "" | clean))')
# bracketed paste so newlines don't submit the prompt; sent in pieces because one
# command-line argument is limited in size (128 KiB on Linux)
paste() {
  "$herdr" pane send-text "$agent" $'\e[200~' >/dev/null || return 1
  local i
  for ((i = 0; i < ${#body}; i += 16000)); do
    "$herdr" pane send-text "$agent" "${body:i:16000}" >/dev/null || return 1
  done
  "$herdr" pane send-text "$agent" $'\e[201~' >/dev/null
}
if paste; then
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
