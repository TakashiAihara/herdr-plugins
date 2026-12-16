#!/usr/bin/env bash
# Runs notes.sh against a fake herdr that records every call and answers pane get /
# plugin pane open / close from files the cases set up, and edit.sh against a fake vim.
set -u
unset HERDR_PANE_ID HERDR_WORKSPACE_ID HERDR_PLUGIN_EVENT_JSON TMUX TMUX_PANE
export EDITOR=false VISUAL=false
here="$(cd "$(dirname "$0")" && pwd)"
script="$here/../notes.sh"
tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"

cat > "$tmp/bin/herdr" <<'FAKE'
#!/usr/bin/env bash
printf '%s\t' "$@" >> "$FAKE_CALLS"; echo >> "$FAKE_CALLS"
case "$1 $2" in
  "pane get") cat "$FAKE_DIR/get.$3" 2>/dev/null || { echo '{"error":{"code":"pane_not_found"}}'; exit 1; } ;;
  "plugin pane")
    case "$3" in
      open) [ -e "$FAKE_DIR/open.fail" ] && { echo '{"error":{"code":"x"}}'; exit 1; }
        echo '{"result":{"plugin_pane":{"entrypoint":"edit","pane":{"label":"Notes","pane_id":"w7:p9","tab_id":"w7:t1","terminal_id":"term_new","workspace_id":"w7"},"plugin_id":"takashiaihara.workspace-notes"},"type":"plugin_pane_opened"}}' ;;
      close) [ -e "$FAKE_DIR/close.fail" ] && { echo '{"error":{"code":"plugin_pane_not_found"}}'; exit 1; }
        echo '{"result":{"type":"plugin_pane_closed"}}' ;;
    esac ;;
esac
exit 0
FAKE
chmod +x "$tmp/bin/herdr"

fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
ev() { printf '{"event":"pane_agent_detected","data":{"type":"pane_agent_detected","pane_id":"%s","workspace_id":"%s","agent":"claude"}}' "$1" "$2"; }

# run <mode> [VAR=value...]: fresh calls log; state, data and fake replies persist per case.
run() {
  local mode="$1"; shift
  : > "$tmp/calls"
  env PATH="$tmp/bin:$PATH" HERDR_BIN_PATH="$tmp/bin/herdr" FAKE_CALLS="$tmp/calls" FAKE_DIR="$tmp/fake" \
    HERDR_PLUGIN_STATE_DIR="$tmp/state" XDG_DATA_HOME="$tmp/data" "$@" bash "$script" "$mode" > "$tmp/out" 2>&1
}
reset() { rm -rf "$tmp/state" "$tmp/data" "$tmp/fake"; mkdir -p "$tmp/fake"; }
called() { command -p grep -qF -- "$1" "$tmp/calls"; }
note="$tmp/data/herdr/workspace-notes/w7.md"

# 1. An agent shows up: the note opens to the right of that pane without taking focus.
reset
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)" HERDR_PANE_ID=w9:p9 HERDR_WORKSPACE_ID=w9; rc=$?
check "open: exits 0" '[ $rc = 0 ]'
check "open: opens the edit pane next to the event's pane, not the focused one" \
  'called "$(printf "plugin\tpane\topen\t--plugin\ttakashiaihara.workspace-notes\t--entrypoint\tedit\t--placement\tsplit\t--direction\tright\t--target-pane\tw7:p2\t--no-focus\t--env\tWORKSPACE_NOTE=$note\t")"'
check "open: narrows the note to 30%" 'called "$(printf "pane\tresize\t--pane\tw7:p2\t--direction\tright\t--amount\t0.2\t")"'
check "open: creates an empty note named after the workspace id" '[ -f "$note" ] && [ ! -s "$note" ]'
check "open: records the pane and its terminal" '[ "$(cat "$tmp/state/w7.pane")" = "w7:p9 term_new" ]'

# 2. An existing note is kept as it is.
printf 'goal: ship\n' > "$note"; rm -f "$tmp/state/w7.pane"
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)"
check "open: keeps what the note already says" '[ "$(cat "$note")" = "goal: ship" ]'

# 3. Another agent in the same workspace while the note is open: nothing new.
echo '{"result":{"pane":{"pane_id":"w7:p9","terminal_id":"term_new","workspace_id":"w7"}}}' > "$tmp/fake/get.w7:p9"
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p5 w7)"
check "open while open: no second pane" '! called "$(printf "pane\topen")"'

# 4. The recorded pane id now names another terminal: the note is not open any more.
echo '{"result":{"pane":{"pane_id":"w7:p9","terminal_id":"term_other","workspace_id":"w7"}}}' > "$tmp/fake/get.w7:p9"
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p5 w7)"
check "open with a reused pane id: opens the note again" 'called "$(printf "pane\topen")"'

# 5. Toggle while open: the pane closes and the workspace remembers it.
echo '{"result":{"pane":{"pane_id":"w7:p9","terminal_id":"term_new","workspace_id":"w7"}}}' > "$tmp/fake/get.w7:p9"
run toggle HERDR_PANE_ID=w7:p2 HERDR_WORKSPACE_ID=w7; rc=$?
check "toggle close: exits 0" '[ $rc = 0 ]'
check "toggle close: closes the note pane" 'called "$(printf "plugin\tpane\tclose\tw7:p9\t")"'
check "toggle close: marks the workspace closed" '[ -e "$tmp/state/w7.closed" ] && [ ! -e "$tmp/state/w7.pane" ]'
check "toggle close: keeps the note" '[ "$(cat "$note")" = "goal: ship" ]'

# 6. A later agent in a closed workspace leaves it closed.
rm -f "$tmp/fake/get.w7:p9"
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)"; rc=$?
check "open after toggle close: stays closed" '[ $rc = 0 ] && ! called "$(printf "pane\topen")"'

# 7. Toggle in a closed workspace opens the note focused and forgets the mark.
run toggle HERDR_PANE_ID=w7:p2 HERDR_WORKSPACE_ID=w7; rc=$?
check "toggle open: opens focused next to the focused pane" \
  '[ $rc = 0 ] && called "$(printf -- "--target-pane\tw7:p2\t--focus\t")"'
check "toggle open: clears the closed mark" '[ ! -e "$tmp/state/w7.closed" ] && [ -e "$tmp/state/w7.pane" ]'

# 8. A failed close keeps the state as it was.
echo '{"result":{"pane":{"pane_id":"w7:p9","terminal_id":"term_new","workspace_id":"w7"}}}' > "$tmp/fake/get.w7:p9"
: > "$tmp/fake/close.fail"
run toggle HERDR_PANE_ID=w7:p2 HERDR_WORKSPACE_ID=w7; rc=$?
check "failed close: exits non-zero and keeps the pane record" '[ $rc != 0 ] && [ -e "$tmp/state/w7.pane" ] && [ ! -e "$tmp/state/w7.closed" ]'

# 9. A failed open records nothing.
reset; : > "$tmp/fake/open.fail"
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)"; rc=$?
check "failed open: says it could not open, no pane record, no resize" \
  '[ $rc = 1 ] && command -p grep -q "could not open the note next to w7:p2" "$tmp/out" && [ ! -e "$tmp/state/w7.pane" ] && ! called "$(printf "pane\tresize")"'

# 10. Inputs that are not what Herdr sends.
reset
run open HERDR_PLUGIN_EVENT_JSON='{"event":"pane_created","data":{"type":"pane_created","pane_id":"w7:p2","workspace_id":"w7"}}'; rc=$?
check "other event: exits 0 and calls nothing" '[ $rc = 0 ] && [ ! -s "$tmp/calls" ]'
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 '../w7')"; rc=$?
check "workspace id with a path in it: refused, no file" '[ $rc = 1 ] && [ ! -s "$tmp/calls" ] && [ ! -e "$tmp/data" ]'
run toggle HERDR_PANE_ID=w7:p2; rc=$?
check "toggle without a workspace: refused" '[ $rc = 1 ] && command -p grep -q "no usable workspace" "$tmp/out"'
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)" HERDR_PLUGIN_STATE_DIR=; rc=$?
check "no state dir: refused" '[ $rc = 1 ] && [ ! -s "$tmp/calls" ] && command -p grep -q "no usable workspace" "$tmp/out"'
run toggle HERDR_WORKSPACE_ID=w7; rc=$?
check "toggle without a pane: refused" '[ $rc = 1 ] && [ ! -s "$tmp/calls" ] && command -p grep -q "no usable workspace" "$tmp/out"'
run bogus; rc=$?
check "unknown mode: usage error" '[ $rc = 2 ]'

# 11. edit.sh starts vim on the note with the autosave script and no swap file.
cat > "$tmp/bin/vim" <<'FAKE'
#!/usr/bin/env bash
printf '%s\t' "$@" > "$FAKE_CALLS"
FAKE
chmod +x "$tmp/bin/vim"
env PATH="$tmp/bin:$PATH" FAKE_CALLS="$tmp/calls" HERDR_PLUGIN_ROOT="$here/.." WORKSPACE_NOTE="$tmp/n.md" bash "$here/../edit.sh"
check "edit: vim -n -S notes.vim -- <note>" '[ "$(cat "$tmp/calls")" = "$(printf -- "-n\t-S\t%s\t--\t%s\t" "$here/../notes.vim" "$tmp/n.md")" ]'
env PATH="$tmp/bin:$PATH" FAKE_CALLS="$tmp/calls" HERDR_PLUGIN_ROOT="$here/.." bash "$here/../edit.sh" 2>/dev/null; rc=$?
check "edit: refuses to start without a note" '[ $rc != 0 ]'

exit $fail
