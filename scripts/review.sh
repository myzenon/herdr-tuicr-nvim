#!/usr/bin/env bash
# Runs tuicr in its own herdr pane. Usage: review.sh <agent-pane-id | -> [tuicr scope args...]
#   agent "-": not known yet (review started from nvim); picked on the first send
#   no scope args: uncommitted changes (-w), only this folder when inside a bigger repo
#   e.g. "-r abc123~1..HEAD" (commits), "pr 42" (pull request), "-A" (all files: nvim's
#   free comments on files outside the change)
# Ctrl+T s sends + clears while tuicr stays open. Quitting tuicr closes the pane;
# ZZ / :wq also sends what is left.
#
# State file $state/<pane id>, one key=value per line (read by send.sh and nvim):
#   agent, errfile (tuicr's stderr: "tuicr-session: <slug>"), root, all (1 = all-files)
agent="$1"; shift
[ "$agent" = "-" ] && agent=""
dir=$(cd -- "$(dirname -- "$0")" && pwd)
herdr="${HERDR_BIN_PATH:-herdr}"
state="${XDG_STATE_HOME:-$HOME/.local/state}/herdr-tuicr-nvim"
tmp=""
close() {
  [ -n "$tmp" ] && rm -rf "$tmp" "$state/$HERDR_PANE_ID"
  "$herdr" pane close "$HERDR_PANE_ID" >/dev/null 2>&1
  exit
}

prefix=$(git rev-parse --show-prefix 2>/dev/null) || { echo "Not a git repo: $PWD"; read -r -n1 -p "Press a key to close"; close; }
if [ $# -gt 0 ]; then
  args=("$@")
else
  args=(-w) # default: uncommitted changes (staged + unstaged)
  [ -n "$prefix" ] && args+=(-p "$prefix") # only this folder when it is inside a bigger repo
fi
all=0; [[ " ${args[*]} " == *" -A "* ]] && all=1
root=$(git rev-parse --show-toplevel)

# register this pane so Ctrl+T s (send.sh) and nvim know the agent and the tuicr session
tmp=$(mktemp -d)
mkdir -p "$state"
printf 'agent=%s\nerrfile=%s\nroot=%s\nall=%s\n' "$agent" "$tmp/err" "$root" "$all" >"$state/$HERDR_PANE_ID"
trap 'rm -rf "$tmp" "$state/$HERDR_PANE_ID"' EXIT
trap 'exit 129' HUP TERM # pane closed (e.g. nvim exits): still run the cleanup above
export HERDR_TUICR_REVIEW="$state/$HERDR_PANE_ID" # nvim opened from tuicr (e) attaches to this review

clear
tuicr "${args[@]}" --no-update-check --stdout 2>"$tmp/err" >"$tmp/out"
# quit with ZZ / :wq exported comments: send them (send.sh picks the agent if needed);
# quit with q: just close. The comments are still in the tuicr session either way.
if [ -s "$tmp/out" ]; then
  slug=$(sed -n 's/^tuicr-session: //p' "$tmp/err" | tail -1)
  file=$(tuicr review list --repo "$root" 2>/dev/null | jq -r --arg s "$slug" '[.[] | select(.slug==$s)][0].path // empty')
  [ -n "$file" ] && bash "$dir/send.sh" --session "$file" --root "$root" --agent "$agent"
fi
close
