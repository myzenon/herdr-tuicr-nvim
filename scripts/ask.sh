#!/usr/bin/env bash
# Popup: ask which folder to review, then open review.sh in a split beside the agent.
herdr="${HERDR_BIN_PATH:-herdr}"
agent="$REVIEW_AGENT"
cd -- "$REVIEW_CWD" 2>/dev/null || true
while :; do
  printf '\n  \e[1mReview folder\e[0m  \e[2m(Enter = %s · Ctrl+C = cancel)\e[0m\n\n  > ' "${PWD/#$HOME/\~}"
  read -r -e dir || exit 0
  target="$PWD"
  [ -n "$dir" ] && target=$(cd -- "$dir" 2>/dev/null && pwd)
  if [ -z "$target" ]; then printf '  \e[31mFolder not found: %s\e[0m\n' "$dir"; continue; fi
  if ! git -C "$target" rev-parse --git-dir >/dev/null 2>&1; then printf '  \e[31mNot a git repo: %s\e[0m\n' "$target"; continue; fi
  break
done
new=$("$herdr" pane split --pane "$agent" --direction right --cwd "$target" --focus | jq -r '.result.pane.pane_id')
"$herdr" pane run "$new" "bash '$HERDR_PLUGIN_ROOT/scripts/review.sh' '$agent'" >/dev/null
