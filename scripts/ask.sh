#!/usr/bin/env bash
# Popup: ask which folder to review, then open review.sh in a split beside the agent.
# Drawn like herdr's own input dialogs: label, input field, clickable buttons.
#   Enter = open · Esc = cancel · Tab = complete folder
#   Ctrl+W = delete path part · Ctrl+U = clear · arrows / Ctrl+A / Ctrl+E = move
herdr="${HERDR_BIN_PATH:-herdr}"
agent="$REVIEW_AGENT"
cd -- "$REVIEW_CWD" 2>/dev/null || true
# read -n1 reads characters, not bytes, only in a UTF-8 locale
[ -z "${LC_ALL:-}${LC_CTYPE:-}${LANG:-}" ] && export LC_ALL=C.UTF-8

# /home/me/x <-> ~/x (only at a path boundary)
tilde() { case "$1" in "$HOME") echo "~" ;; "$HOME"/*) echo "~${1#"$HOME"}" ;; *) echo "$1" ;; esac; }
untilde() { case "$1" in "~") echo "$HOME" ;; "~/"*) echo "$HOME/${1#"~/"}" ;; *) echo "$1" ;; esac; }

text=$(tilde "$PWD") # prefilled: the agent's folder
cur=${#text}            # cursor position in text
err=""

E=$'\e'
BOLD="$E[1m" RESET="$E[0m" RED="$E[31m"
FIELD="$E[48;2;44;47;64m"               # input field background
BTN="$E[48;2;44;47;64m"                 # button
BTN_MAIN="$E[1;38;2;26;27;38;48;2;125;159;214m" # main button (Enter)
ROW_BTN=6                               # screen row of the buttons (for mouse clicks)
open_x=(0 0) cancel_x=(0 0)             # column range of each button

saved_stty=$(stty -g)
cleanup() { stty "$saved_stty"; printf '%s' "$E[?1000l$E[?1006l$E[?25h$E[0m"; }
trap cleanup EXIT
stty -echo -icanon min 1 time 0
printf '%s' "$E[?25l$E[?1000h$E[?1006h" # own cursor; mouse clicks on

draw() {
  local cols field shown pos
  cols=$(tput cols)
  field=$((cols - 4)) # 2 spaces margin on each side
  ((field < 10)) && field=10
  # window of the text that keeps the cursor visible; "…" marks hidden text on the left
  shown="$text" pos=$cur
  if ((${#text} + 1 > field)); then
    local start=$((cur + 2 - field))
    ((start < 1)) && start=1
    shown="…${text:start:field-1}" pos=$((cur - start + 1))
    shown="${shown:0:field}"
  fi
  local before="${shown:0:pos}" at="${shown:pos:1}" after="${shown:pos+1}"
  [ -z "$at" ] && at=" "
  local pad=$((field - ${#shown} - (pos >= ${#shown} ? 1 : 0)))
  ((pad < 0)) && pad=0

  # row 1 blank, row 2 label, row 3 blank, row 4 field, row 5 error (or blank), row 6 buttons
  printf '%s' "$E[H$E[2J"
  printf '\n  %s\n\n' "${BOLD}Target folder:${RESET}"
  printf '  %s%s%s%s%s%*s%s\n' "$FIELD" "$before" "$E[7m" "$at" "$E[27m" $((pad + ${#after})) "$after" "$RESET"
  printf '  %s\n' "${err:+$RED$err$RESET}"
  local b1=" ↵ open " b2=" esc cancel " gap=4
  local left=$(((cols - ${#b1} - gap - ${#b2}) / 2))
  ((left < 0)) && left=0
  open_x=($((left + 1)) $((left + ${#b1})))
  cancel_x=($((left + ${#b1} + gap + 1)) $((left + ${#b1} + gap + ${#b2})))
  printf '%*s%s%*s%s' "$left" "" "$BTN_MAIN$b1$RESET" "$gap" "" "$BTN$b2$RESET"
}

complete_dir() {
  local typed matches common m
  typed=$(untilde "$text")
  mapfile -t matches < <(compgen -d -- "$typed")
  ((${#matches[@]} == 0)) && return
  if ((${#matches[@]} == 1)); then
    common="${matches[0]}/"
  else
    common="${matches[0]}"
    for m in "${matches[@]}"; do
      while [ "${m#"$common"}" = "$m" ]; do common="${common%?}"; done
    done
  fi
  [[ "$text" == "~"* ]] && common=$(tilde "$common")
  text="$common" cur=${#text}
}

submit() {
  local dir target new
  dir=$(untilde "$text") target="$PWD"
  [ -n "$dir" ] && target=$(cd -- "$dir" 2>/dev/null && pwd)
  if [ -z "$target" ]; then err="Folder not found"; return 1; fi
  if ! git -C "$target" rev-parse --git-dir >/dev/null 2>&1; then err="Not a git repo"; return 1; fi
  new=$("$herdr" pane split --pane "$agent" --direction right --cwd "$target" --focus 2>/dev/null |
    jq -r '.result.pane.pane_id // empty')
  if [ -z "$new" ]; then err="Could not open a split beside the agent"; return 1; fi
  cleanup
  "$herdr" pane run "$new" "bash $(printf '%q' "$HERDR_PLUGIN_ROOT/scripts/review.sh") $(printf '%q' "$agent")" >/dev/null
  exit 0
}

# mouse: ESC [ < button ; x ; y M (press) / m (release); act on left-button press
click() {
  local data="" ch
  while IFS= read -rsn1 ch; do
    [[ "$ch" == [Mm] ]] && break
    data+="$ch"
  done
  [ "$ch" = M ] || return
  local b x y
  IFS=';' read -r b x y <<<"$data"
  ((b == 0 && y == ROW_BTN)) || return
  if ((x >= open_x[0] && x <= open_x[1])); then submit
  elif ((x >= cancel_x[0] && x <= cancel_x[1])); then exit 0
  fi
}

trap draw WINCH
trap '' INT # Ctrl+C does nothing (Esc cancels)
while :; do
  draw
  IFS= read -rsn1 key
  rc=$?
  ((rc > 128)) && continue # interrupted by a resize: redraw
  ((rc != 0)) && exit 0
  err=""
  case "$key" in
    "") submit ;;                        # Enter
    $'\t') complete_dir ;;
    $'\x15') text="${text:cur}" cur=0 ;; # Ctrl+U: delete to start
    $'\x17') # Ctrl+W: delete the path part before the cursor
      before="${text:0:cur}"
      before="${before%/}"
      before="${before%"${before##*/}"}"
      text="$before${text:cur}" cur=${#before} ;;
    $'\x01') cur=0 ;;                    # Ctrl+A
    $'\x05') cur=${#text} ;;             # Ctrl+E
    $'\x7f' | $'\b')                     # Backspace
      ((cur > 0)) && text="${text:0:cur-1}${text:cur}" && ((cur--)) ;;
    "$E")
      IFS= read -rsn2 -t 0.03 seq
      case "$seq" in
        "") exit 0 ;; # Esc alone: cancel
        "[<") click ;;
        "[D") ((cur > 0)) && ((cur--)) ;;
        "[C") ((cur < ${#text})) && ((cur++)) ;;
        "[H") cur=0 ;;
        "[F") cur=${#text} ;;
        "[3") IFS= read -rsn1 -t 0.03 _; text="${text:0:cur}${text:cur+1}" ;; # Delete
        "["*) # any other key sequence (PgUp, Ctrl+Left, F5…): skip the rest of it
          [[ "${seq:1}" == [@-~] ]] || while IFS= read -rsn1 -t 0.03 c && [[ "$c" != [@-~] ]]; do :; done ;;
      esac ;;
    *)
      [[ "$key" =~ [[:cntrl:]] ]] && continue
      text="${text:0:cur}$key${text:cur}"
      ((cur++)) ;;
  esac
done
