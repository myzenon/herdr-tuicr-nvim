#!/usr/bin/env bash
# Runs in its own herdr pane. Usage: review.sh <agent-pane-id>
# Ctrl+T s sends + clears while tuicr stays open; quitting tuicr (ZZ/:wq) also sends what is left.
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
while :; do
  clear
  tuicr "${args[@]}" --stdout 2>"$tmp/err" >"$tmp/out"
  slug=$(sed -n 's/^tuicr-session: //p' "$tmp/err" | tail -1)
  if [ -s "$tmp/out" ]; then
    # bracketed paste so newlines don't submit the prompt
    if "$herdr" pane send-text "$agent" $'\e[200~'"$(cat "$tmp/out")"$'\e[201~' >/dev/null; then
      file=$(tuicr review list --all 2>/dev/null | jq -r --arg s "$slug" '[.[] | select(.slug==$s)][0].path // empty')
      [ -n "$file" ] && tuicr review clearc --session "$file" >/dev/null
      echo "✔ Comments sent to the agent and cleared."
    else
      echo "✘ Could not send. Comments are kept in tuicr."
    fi
  else
    echo "No comments left to send."
  fi
  read -r -n1 -p "Enter = review again · q = close " key; echo
  [ "$key" = q ] && close
done
