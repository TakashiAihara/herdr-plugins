#!/usr/bin/env bash
# Keeps one note per workspace in a plain markdown file named after the workspace id and
# shows it in vim to the right of a pane. "open" runs when Herdr detects an agent and
# opens the note unless the toggle closed it in that workspace; "toggle" closes an open
# note and remembers that, or opens it again.
set -u

herdr="${HERDR_BIN_PATH:-herdr}"
state="${HERDR_PLUGIN_STATE_DIR:-}"
dir="${XDG_DATA_HOME:-$HOME/.local/share}/herdr/workspace-notes"
mode="${1:-}"
ws="${HERDR_WORKSPACE_ID:-}"
pane="${HERDR_PANE_ID:-}"

case "$mode" in
  open)
    re='"data":\{"type":"pane_agent_detected","pane_id":"([^"]+)","workspace_id":"([^"]+)"'
    [[ "${HERDR_PLUGIN_EVENT_JSON:-}" =~ $re ]] || exit 0
    pane="${BASH_REMATCH[1]}"
    ws="${BASH_REMATCH[2]}"
    ;;
  toggle) ;;
  *) echo "usage: notes.sh open|toggle" >&2; exit 2 ;;
esac

# The workspace id becomes a file name, so only the characters Herdr uses in it pass.
if [[ -z "$state" || -z "$pane" || ! "$ws" =~ ^[A-Za-z0-9_-]+$ ]]; then
  echo "workspace-notes: Herdr gave no usable workspace or pane (workspace '$ws', pane '$pane', state dir '$state')" >&2
  exit 1
fi
mkdir -p "$state" "$dir" || exit 1

# Prints the note pane this plugin opened for the workspace while it is still that pane:
# the terminal id is checked too, because a pane id alone could later name another pane.
open_pane() {
  local id term
  [[ -f "$state/$ws.pane" ]] || return 1
  read -r id term < "$state/$ws.pane" || return 1
  [[ "$("$herdr" pane get "$id" 2>/dev/null)" == *"\"terminal_id\":\"$term\""* ]] || return 1
  echo "$id"
}

if p="$(open_pane)"; then
  [[ "$mode" == toggle ]] || exit 0
  out="$("$herdr" plugin pane close "$p" 2>&1)" || { echo "workspace-notes: could not close $p: $out" >&2; exit 1; }
  rm -f "$state/$ws.pane"
  : > "$state/$ws.closed" || exit 1
  exit 0
fi

focus=--focus
if [[ "$mode" == open ]]; then
  [[ -e "$state/$ws.closed" ]] && exit 0
  focus=--no-focus
fi

# shortcut: two agents detected in one workspace at the same moment can each open a
# note pane; add a lock if that shows up.
note="$dir/$ws.md"
[[ -e "$note" ]] || : > "$note" || exit 1
out="$("$herdr" plugin pane open --plugin takashiaihara.workspace-notes --entrypoint edit \
  --placement split --direction right --target-pane "$pane" "$focus" --env "WORKSPACE_NOTE=$note" 2>&1)" ||
  { echo "workspace-notes: could not open the note next to $pane: $out" >&2; exit 1; }
re='"pane_id":"([^"]+)".*"terminal_id":"([^"]+)"'
[[ "$out" =~ $re ]] || { echo "workspace-notes: unexpected reply from plugin pane open: $out" >&2; exit 1; }
printf '%s %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" > "$state/$ws.pane" || exit 1
rm -f "$state/$ws.closed"

# The split starts at half and half; moving the divider 0.2 to the right leaves the
# note 30% of the pane it was opened from.
"$herdr" pane resize --pane "$pane" --direction right --amount 0.2 >/dev/null 2>&1 ||
  echo "workspace-notes: opened the note but could not narrow it" >&2
exit 0
