#!/usr/bin/env bash
# Keeps one note per workspace in a plain markdown file named after the workspace id and
# shows it in vim to the right of a pane. "open" runs when Herdr detects an agent and
# opens the note unless the toggle closed it in that workspace; "toggle" closes an open
# note and remembers that, or opens it again; "focus" moves between the note and the
# pane to its left, opening the note first when it is not open.
set -u
umask 077

herdr="${HERDR_BIN_PATH:-herdr}"
state="${HERDR_PLUGIN_STATE_DIR:-}"
dir="${XDG_DATA_HOME:-$HOME/.local/share}/herdr/workspace-notes"
mode="${1:-}"
ws="${HERDR_WORKSPACE_ID:-}"
pane="${HERDR_PANE_ID:-}"
json="${HERDR_PLUGIN_EVENT_JSON:-}"

case "$mode" in
  open)
    re='"data":\{"type":"pane_agent_detected","pane_id":"([^"]+)","workspace_id":"([^"]+)"'
    if [[ ! "$json" =~ $re ]]; then
      [[ "$json" == *'"type":"pane_agent_detected"'* ]] || exit 0
      echo "workspace-notes: pane_agent_detected in a shape this plugin does not know: $json" >&2
      exit 1
    fi
    pane="${BASH_REMATCH[1]}"
    ws="${BASH_REMATCH[2]}"
    ;;
  toggle | focus) ;;
  *) echo "usage: notes.sh open|toggle|focus" >&2; exit 2 ;;
esac

# The workspace id becomes a file name, so only the characters Herdr uses in ids pass.
if [[ -z "$state" || ! "$pane" =~ ^[A-Za-z0-9_:-]+$ || ! "$ws" =~ ^[A-Za-z0-9_-]+$ ]]; then
  echo "workspace-notes: Herdr gave no usable workspace or pane (workspace '$ws', pane '$pane', state dir '$state')" >&2
  exit 1
fi
mkdir -p "$state" "$dir" && chmod 700 "$dir" || exit 1

# One run per workspace at a time: two agents detected together would otherwise each
# open a pane and record only one. The lock is a file created with noclobber (O_EXCL):
# mkdir is not exclusive with every coreutils (uutils mkdir let both of two concurrent
# calls succeed in 51 of 200 tries). A lock older than a minute was left by a run that
# was killed and is taken over.
# shortcut: a toggle that finds the lock held is dropped, and two runs taking over the
# same stale lock can both run; queue or rename-based takeover if either shows up.
lock="$state/$ws.lock"
take_lock() { (set -C; : > "$lock") 2>/dev/null; }
if ! take_lock; then
  [[ -n "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]] || exit 0
  rm -f "$lock"
  take_lock || exit 0
fi
trap 'rm -f "$lock"' EXIT

# Returns 0 when the recorded note pane is still that pane (the terminal id is checked
# too, because a pane id alone could later name another pane), 3 when Herdr restored it
# after a restart as a plain shell (same id and label, new terminal), 2 when Herdr could
# not be asked, and 1 otherwise. Sets recorded to the recorded pane id and served to the
# pane the note was opened next to.
recorded=""
served=""
check_pane() {
  local id term out
  [[ -f "$state/$ws.pane" ]] || return 1
  read -r id term served < "$state/$ws.pane" || return 1
  if ! out="$("$herdr" pane get "$id" 2>&1)"; then
    [[ "$out" == *'"code":"pane_not_found"'* ]] && return 1
    echo "workspace-notes: could not look up the note pane $id: $out" >&2
    return 2
  fi
  recorded="$id"
  [[ "$out" == *"\"terminal_id\":\"$term\""* ]] && return 0
  # On an agent event that pane is never closed: an agent started in a restored note
  # shell is the user's. The toggle may close it: it was pressed in that shell.
  [[ ( "$mode" == toggle || "$id" != "$pane" ) && "$out" == *'"label":"Notes"'* && "$out" == *"\"workspace_id\":\"$ws\""* ]] && return 3
  return 1
}

check_pane
case $? in
  0)
    if [[ "$mode" == focus ]]; then
      if [[ "$pane" != "$recorded" ]]; then
        out="$("$herdr" plugin pane focus "$recorded" 2>&1)" || { echo "workspace-notes: could not move the focus: $out" >&2; exit 1; }
        exit 0
      fi
      # Back from the note: to the pane it was opened next to. Herdr focuses a pane by
      # id only when it runs an agent, so otherwise the left neighbour, where the note
      # was opened from in the default layout.
      [[ -n "$served" ]] && "$herdr" agent focus "$served" >/dev/null 2>&1 && exit 0
      out="$("$herdr" pane focus --pane "$recorded" --direction left 2>&1)" || { echo "workspace-notes: could not move the focus: $out" >&2; exit 1; }
      [[ "$out" == *'"changed":false'* ]] && { echo "workspace-notes: no pane to go back to from the note" >&2; exit 1; }
    fi
    [[ "$mode" == toggle ]] || exit 0
    out="$("$herdr" plugin pane close "$recorded" 2>&1)" || { echo "workspace-notes: could not close $recorded: $out" >&2; exit 1; }
    rm -f "$state/$ws.pane"
    : > "$state/$ws.closed" || exit 1
    exit 0
    ;;
  2) exit 1 ;;
  3)
    out="$("$herdr" pane close "$recorded" 2>&1)" || { echo "workspace-notes: could not close the restored note pane $recorded: $out" >&2; exit 1; }
    rm -f "$state/$ws.pane"
    # What the user saw was an open note, so the toggle closes it and stops there.
    if [[ "$mode" == toggle ]]; then
      : > "$state/$ws.closed" || exit 1
      exit 0
    fi

    ;;
esac

focus=--focus
if [[ "$mode" == open ]]; then
  [[ -e "$state/$ws.closed" ]] && exit 0
  focus=--no-focus
fi
command -v vim >/dev/null || { echo "workspace-notes: vim is not on PATH" >&2; exit 1; }

# The file is not created here: vim creates it on the first write, so a workspace where
# nothing was written leaves no file behind.
note="$dir/$ws.md"
out="$("$herdr" plugin pane open --plugin takashiaihara.workspace-notes --entrypoint edit \
  --placement split --direction right --target-pane "$pane" "$focus" --env "WORKSPACE_NOTE=$note" 2>&1)" ||
  { echo "workspace-notes: could not open the note next to $pane: $out" >&2; exit 1; }
re='"pane_id":"([^"]+)".*"terminal_id":"([^"]+)"'
[[ "$out" =~ $re ]] || { echo "workspace-notes: unexpected reply from plugin pane open: $out" >&2; exit 1; }
printf '%s %s %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "$pane" > "$state/$ws.pane" || exit 1
rm -f "$state/$ws.closed"

# The split starts at half and half; moving the divider 0.2 to the right leaves the
# note 30% of the pane it was opened from.
out="$("$herdr" pane resize --pane "$pane" --direction right --amount 0.2 2>&1)" ||
  { echo "workspace-notes: opened the note but could not narrow it: $out" >&2; exit 1; }
exit 0
