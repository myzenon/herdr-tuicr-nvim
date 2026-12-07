#!/usr/bin/env bash
# Runs in its own herdr pane. Usage: review.sh <agent-pane-id>
# Ctrl+T s sends + clears while tuicr stays open. Quitting tuicr closes the pane;
# ZZ / :wq also sends what is left.
agent="$1"
herdr="${HERDR_BIN_PATH:-herdr}"
close() { rm -rf "$tmp" "$state/$HERDR_PANE_ID"; "$herdr" pane close "$HERDR_PANE_ID" >/dev/null 2>&1; exit; }

prefix=$(git rev-parse --show-prefix 2>/dev/null) || { echo "Not a git repo: $PWD"; read -r -n1 -p "Press a key to close"; close; }
args=(--no-update-check -w) # default: uncommitted changes (staged + unstaged)
[ -n "$prefix" ] && args+=(-p "$prefix") # only this folder when it is inside a bigger repo

tmp=$(mktemp -d)
# register this pane so Ctrl+T s (send.sh) knows the agent and the tuicr session
state="${XDG_STATE_HOME:-$HOME/.local/state}/herdr-tuicr-nvim"; mkdir -p "$state"
printf 'agent=%q\nerrfile=%q\nroot=%q\n' "$agent" "$tmp/err" "$(git rev-parse --show-toplevel)" > "$state/$HERDR_PANE_ID"
trap 'rm -rf "$tmp" "$state/$HERDR_PANE_ID"' EXIT
notify() { "$herdr" notification show "herdr-tuicr-nvim" --body "$1" >/dev/null 2>&1; }
clear
tuicr "${args[@]}" --stdout 2>"$tmp/err" >"$tmp/out"
# quit with ZZ / :wq exported comments: send them; quit with q: just close
if [ -s "$tmp/out" ]; then
  slug=$(sed -n 's/^tuicr-session: //p' "$tmp/err" | tail -1)
  # bracketed paste so newlines don't submit the prompt
  if "$herdr" pane send-text "$agent" $'\e[200~'"$(cat "$tmp/out")"$'\e[201~' >/dev/null; then
    file=$(tuicr review list --all 2>/dev/null | jq -r --arg s "$slug" '[.[] | select(.slug==$s)][0].path // empty')
    [ -n "$file" ] && tuicr review clearc --session "$file" >/dev/null
    notify "Comments sent to the agent"
    "$herdr" agent focus "$agent" >/dev/null 2>&1
  else
    notify "Could not send. Comments are kept in tuicr."
  fi
fi
close
