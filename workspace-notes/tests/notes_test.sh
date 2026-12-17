#!/usr/bin/env bash
# Runs notes.sh against a fake herdr that records every call and answers pane get /
# plugin pane open / close / resize from files each case sets up, edit.sh against a fake
# vim, and notes.vim in a real vim under a pty when vim and script are there.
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
  "pane get") cat "$FAKE_DIR/get.$3" 2>/dev/null && exit 0
    [ -e "$FAKE_DIR/get.fail" ] && { echo '{"error":{"code":"server_not_running"}}'; exit 1; }
    echo '{"error":{"code":"pane_not_found","message":"pane not found"}}'; exit 1 ;;
  "pane close") [ -e "$FAKE_DIR/paneclose.fail" ] && { echo '{"error":{"code":"x"}}'; exit 1; }; echo '{"result":{}}' ;;
  "pane resize") [ -e "$FAKE_DIR/resize.fail" ] && { echo '{"error":{"code":"x"}}'; exit 1; }; echo '{"result":{}}' ;;
  "pane focus") [ -e "$FAKE_DIR/focus.fail" ] && { echo '{"error":{"code":"x"}}'; exit 1; }
    [ -e "$FAKE_DIR/no_neighbor" ] && { echo '{"result":{"focus":{"changed":false,"reason":"no_neighbor"}}}'; exit 0; }
    echo '{"result":{"focus":{"changed":true}}}' ;;
  "agent focus") [ -e "$FAKE_DIR/agent.$3" ] || { echo '{"error":{"code":"agent_not_found"}}'; exit 1; }; echo '{"result":{}}' ;;
  "plugin pane")
    case "$3" in
      open) [ -e "$FAKE_DIR/open.fail" ] && { echo '{"error":{"code":"x"}}'; exit 1; }
        [ -e "$FAKE_DIR/open.garbled" ] && { echo 'ok'; exit 0; }
        echo '{"result":{"plugin_pane":{"entrypoint":"edit","pane":{"label":"Notes","pane_id":"w7:p9","tab_id":"w7:t1","terminal_id":"term_new","workspace_id":"w7"},"plugin_id":"takashiaihara.workspace-notes"},"type":"plugin_pane_opened"}}' ;;
      close) [ -e "$FAKE_DIR/close.fail" ] && { echo '{"error":{"code":"plugin_pane_not_found"}}'; exit 1; }
        echo '{"result":{"type":"plugin_pane_closed"}}' ;;
      focus) [ -e "$FAKE_DIR/focus.fail" ] && { echo '{"error":{"code":"plugin_pane_not_found"}}'; exit 1; }
        echo '{"result":{"type":"plugin_pane_focused"}}' ;;
    esac ;;
esac
exit 0
FAKE
chmod +x "$tmp/bin/herdr"
# A vim that is only found: opening is checked against PATH before the pane opens.
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/vim"; chmod +x "$tmp/bin/vim"

fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; return 1; fi; }
ev() { printf '{"event":"pane_agent_detected","data":{"type":"pane_agent_detected","pane_id":"%s","workspace_id":"%s","agent":"claude"}}' "$1" "$2"; }
# called <args...>: herdr was called with exactly these arguments.
called() { command -p grep -qxF -- "$(printf '%s\t' "$@")" "$tmp/calls"; }
calls_like() { command -p grep -qF -- "$(printf '%s\t' "$@")" "$tmp/calls"; }
pane_get() { printf '{"id":"cli:pane:get","result":{"pane":{"label":"%s","pane_id":"w7:p9","tab_id":"w7:t1","terminal_id":"%s","workspace_id":"%s"},"type":"pane_info"}}\n' "$1" "$2" "${3:-w7}" > "$tmp/fake/get.w7:p9"; }

# run <mode> [VAR=value...]: fresh calls log; state, data and fake replies persist until reset.
run() {
  local mode="$1"; shift
  : > "$tmp/calls"
  env PATH="$tmp/bin:$PATH" HERDR_BIN_PATH="$tmp/bin/herdr" FAKE_CALLS="$tmp/calls" FAKE_DIR="$tmp/fake" \
    HERDR_PLUGIN_STATE_DIR="$tmp/state" XDG_DATA_HOME="$tmp/data" "$@" bash "$script" "$mode" > "$tmp/out" 2>&1
}
reset() { rm -rf "$tmp/state" "$tmp/data" "$tmp/fake"; mkdir -p "$tmp/fake"; }
said() { command -p grep -qF -- "$1" "$tmp/out"; }
note="$tmp/data/herdr/workspace-notes/w7.md"
open_args() { echo plugin pane open --plugin takashiaihara.workspace-notes --entrypoint edit --placement split --direction right --target-pane "$1" "$2" --env "WORKSPACE_NOTE=$note"; }
record_open() { mkdir -p "$tmp/state"; echo "w7:p9 term_new" > "$tmp/state/w7.pane"; pane_get Notes term_new; }

# 1. An agent shows up: the note opens to the right of that pane without taking focus.
reset
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)" HERDR_PANE_ID=w9:p9 HERDR_WORKSPACE_ID=w9; rc=$?
check "open: exits 0" '[ $rc = 0 ]'
check "open: opens the edit pane next to the event's pane, not the focused one" 'called $(open_args w7:p2 --no-focus)'
check "open: narrows the note to 30%" 'called pane resize --pane w7:p2 --direction right --amount 0.2'
check "open: records the pane and its terminal" '[ "$(cat "$tmp/state/w7.pane")" = "w7:p9 term_new w7:p2" ]'
check "open: leaves no file until vim writes one" '[ ! -e "$note" ]'
check "open: the note directory is private" '[ "$(ls -ld "$tmp/data/herdr/workspace-notes" | cut -c1-10)" = drwx------ ]'
reset; mkdir -p "$tmp/data/herdr/workspace-notes"; chmod 755 "$tmp/data/herdr/workspace-notes"
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)"
check "open: a note directory made earlier with 0755 is made private" '[ "$(ls -ld "$tmp/data/herdr/workspace-notes" | cut -c1-10)" = drwx------ ]'
check "open: releases the lock" '[ ! -e "$tmp/state/w7.lock" ]'

# 2. Another agent in the same workspace while the note is open: nothing new.
reset; record_open
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p5 w7)"; rc=$?
check "open while open: exits 0, looks the pane up, opens and closes nothing" \
  '[ $rc = 0 ] && called pane get w7:p9 && [ "$(wc -l < "$tmp/calls")" -eq 1 ]'

# 3. The recorded pane id now names some other pane: the note opens again, that pane is left alone.
reset; mkdir -p "$tmp/state"; echo "w7:p9 term_new" > "$tmp/state/w7.pane"; pane_get "" term_other
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p5 w7)"; rc=$?
check "open with a reused pane id: opens next to the new agent, closes nothing" \
  '[ $rc = 0 ] && called $(open_args w7:p5 --no-focus) && ! calls_like pane close && ! calls_like plugin pane close'

# 4. After a Herdr restart the note pane is back as a plain shell (same id and label, new terminal).
reset; mkdir -p "$tmp/state"; echo "w7:p9 term_old" > "$tmp/state/w7.pane"; pane_get Notes term_restored
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)"; rc=$?
check "open after restart: closes the restored shell, then opens a live note" \
  '[ $rc = 0 ] && called pane close w7:p9 && called $(open_args w7:p2 --no-focus) && [ "$(cat "$tmp/state/w7.pane")" = "w7:p9 term_new w7:p2" ]'
check "open after restart: closes before it opens" '[ "$(command -p grep -n "pane	close" "$tmp/calls" | cut -d: -f1)" -lt "$(command -p grep -n "pane	open" "$tmp/calls" | cut -d: -f1)" ]'
reset; mkdir -p "$tmp/state"; echo "w7:p9 term_old" > "$tmp/state/w7.pane"; pane_get Notes term_restored w8
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)"; rc=$?
check "a Notes pane of another workspace under the old id is left alone" '[ $rc = 0 ] && ! called pane close w7:p9 && called $(open_args w7:p2 --no-focus)'
reset; mkdir -p "$tmp/state"; echo "w7:p9 term_old" > "$tmp/state/w7.pane"; pane_get Notes term_restored
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p9 w7)"; rc=$?
check "an agent started in the restored note shell: that pane is not closed" '[ $rc = 0 ] && ! called pane close w7:p9 && called $(open_args w7:p9 --no-focus)'
reset; mkdir -p "$tmp/state"; echo "w7:p9 term_old" > "$tmp/state/w7.pane"; pane_get Notes term_restored
run toggle HERDR_PANE_ID=w7:p9 HERDR_WORKSPACE_ID=w7; rc=$?
check "toggle pressed inside the restored shell: closes it, opens nothing" \
  '[ $rc = 0 ] && called pane close w7:p9 && ! calls_like plugin pane open && [ -e "$tmp/state/w7.closed" ]'
reset; mkdir -p "$tmp/state"; echo "w7:p9 term_old" > "$tmp/state/w7.pane"; pane_get Notes term_restored
run toggle HERDR_PANE_ID=w7:p2 HERDR_WORKSPACE_ID=w7; rc=$?
check "toggle after restart: closes the restored shell and keeps the workspace closed" \
  '[ $rc = 0 ] && called pane close w7:p9 && ! calls_like plugin pane open && [ -e "$tmp/state/w7.closed" ] && [ ! -e "$tmp/state/w7.pane" ]'
reset; mkdir -p "$tmp/state"; echo "w7:p9 term_old" > "$tmp/state/w7.pane"; pane_get Notes term_restored; : > "$tmp/fake/paneclose.fail"
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)"; rc=$?
check "restored shell that will not close: exits 1, opens nothing" '[ $rc = 1 ] && said "could not close the restored note pane w7:p9" && ! calls_like plugin pane open'

# 5. The recorded pane is gone (vim quit with :q): the next agent opens the note again.
reset; mkdir -p "$tmp/state"; echo "w7:p9 term_new" > "$tmp/state/w7.pane"
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)"; rc=$?
check "open after the note pane was closed outside the toggle: opens it again" '[ $rc = 0 ] && called pane get w7:p9 && called $(open_args w7:p2 --no-focus)'

# Herdr could not be asked about the recorded pane: nothing is opened on a guess.
reset; mkdir -p "$tmp/state"; echo "w7:p9 term_new" > "$tmp/state/w7.pane"; : > "$tmp/fake/get.fail"
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)"; rc=$?
check "pane get failing for another reason: exits 1, opens nothing" '[ $rc = 1 ] && said "could not look up the note pane w7:p9" && ! calls_like plugin pane open'

# 6. Toggle while open: the pane closes and the workspace remembers it; a later agent leaves it closed.
reset; record_open; mkdir -p "${note%/*}"; printf 'goal: ship\n' > "$note"
run toggle HERDR_PANE_ID=w7:p2 HERDR_WORKSPACE_ID=w7; rc=$?
check "toggle close: closes the note pane" '[ $rc = 0 ] && called plugin pane close w7:p9 && ! calls_like plugin pane open'
check "toggle close: marks the workspace closed and drops the record" '[ -e "$tmp/state/w7.closed" ] && [ ! -e "$tmp/state/w7.pane" ]'
check "toggle close: keeps the note" '[ "$(cat "$note")" = "goal: ship" ]'
rm -f "$tmp/fake/get.w7:p9"
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)"; rc=$?
check "open after toggle close: stays closed" '[ $rc = 0 ] && [ ! -s "$tmp/calls" ]'

# 7. Toggle in a closed workspace opens the note focused and forgets the mark.
run toggle HERDR_PANE_ID=w7:p2 HERDR_WORKSPACE_ID=w7; rc=$?
check "toggle open: opens focused next to the focused pane" '[ $rc = 0 ] && called $(open_args w7:p2 --focus)'
check "toggle open: clears the closed mark" '[ ! -e "$tmp/state/w7.closed" ] && [ -e "$tmp/state/w7.pane" ]'
check "toggle open: the note is as it was" '[ "$(cat "$note")" = "goal: ship" ]'

# 8. Failures on the way.
reset; record_open; : > "$tmp/fake/close.fail"
run toggle HERDR_PANE_ID=w7:p2 HERDR_WORKSPACE_ID=w7; rc=$?
check "failed close: exits 1 and keeps the state" \
  '[ $rc = 1 ] && called plugin pane close w7:p9 && said "could not close w7:p9" && [ -e "$tmp/state/w7.pane" ] && [ ! -e "$tmp/state/w7.closed" ]'
reset; : > "$tmp/fake/open.fail"
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)"; rc=$?
check "failed open: exits 1, no record, no resize" \
  '[ $rc = 1 ] && said "could not open the note next to w7:p2" && [ ! -e "$tmp/state/w7.pane" ] && ! calls_like pane resize'
reset; : > "$tmp/fake/open.garbled"
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)"; rc=$?
check "unreadable open reply: exits 1, no record" '[ $rc = 1 ] && said "unexpected reply from plugin pane open" && [ ! -e "$tmp/state/w7.pane" ]'
reset; : > "$tmp/fake/resize.fail"
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)"; rc=$?
check "failed resize: exits 1 but keeps the opened note recorded" \
  '[ $rc = 1 ] && said "could not narrow it" && [ "$(cat "$tmp/state/w7.pane")" = "w7:p9 term_new w7:p2" ]'

# 8b. The focus key: into the note from elsewhere, back to the left pane from the note.
reset; record_open
run focus HERDR_PANE_ID=w7:p2 HERDR_WORKSPACE_ID=w7; rc=$?
check "focus from the agent: focuses the note, opens and closes nothing" \
  '[ $rc = 0 ] && called plugin pane focus w7:p9 && ! calls_like plugin pane open && ! calls_like plugin pane close && ! calls_like pane focus --pane'
echo "w7:p9 term_new w7:p2" > "$tmp/state/w7.pane"; : > "$tmp/fake/agent.w7:p2"
run focus HERDR_PANE_ID=w7:p9 HERDR_WORKSPACE_ID=w7; rc=$?
check "focus from the note: back to the agent it was opened next to, by id" \
  '[ $rc = 0 ] && called agent focus w7:p2 && ! calls_like pane focus --pane && ! calls_like plugin pane focus && ! calls_like plugin pane open && ! calls_like plugin pane close'
rm -f "$tmp/fake/agent.w7:p2"
run focus HERDR_PANE_ID=w7:p9 HERDR_WORKSPACE_ID=w7; rc=$?
check "focus from the note when that pane runs no agent: back to the pane on its left" \
  '[ $rc = 0 ] && called agent focus w7:p2 && called pane focus --pane w7:p9 --direction left && ! calls_like plugin pane open'
echo "w7:p9 term_new" > "$tmp/state/w7.pane"
run focus HERDR_PANE_ID=w7:p9 HERDR_WORKSPACE_ID=w7; rc=$?
check "focus from the note with a record from the previous version: back to the left" \
  '[ $rc = 0 ] && ! calls_like agent focus && called pane focus --pane w7:p9 --direction left'
: > "$tmp/fake/no_neighbor"
run focus HERDR_PANE_ID=w7:p9 HERDR_WORKSPACE_ID=w7; rc=$?
check "focus from the note with nothing on its left: exits 1 and says so" '[ $rc = 1 ] && said "no pane to go back to"'
rm -f "$tmp/fake/no_neighbor"; : > "$tmp/fake/focus.fail"
run focus HERDR_PANE_ID=w7:p9 HERDR_WORKSPACE_ID=w7; rc=$?
check "focus back that Herdr refuses: exits 1 and says so" '[ $rc = 1 ] && said "could not move the focus"'
run focus HERDR_PANE_ID=w7:p2 HERDR_WORKSPACE_ID=w7; rc=$?
check "focus that Herdr refuses: exits 1 and says so" '[ $rc = 1 ] && said "could not move the focus"'
reset; mkdir -p "$tmp/state"; : > "$tmp/state/w7.closed"
run focus HERDR_PANE_ID=w7:p2 HERDR_WORKSPACE_ID=w7; rc=$?
check "focus with the note closed: opens it focused and clears the closed mark" \
  '[ $rc = 0 ] && called $(open_args w7:p2 --focus) && [ ! -e "$tmp/state/w7.closed" ]'
reset; mkdir -p "$tmp/state"; echo "w7:p9 term_old" > "$tmp/state/w7.pane"; pane_get Notes term_restored
run focus HERDR_PANE_ID=w7:p9 HERDR_WORKSPACE_ID=w7; rc=$?
check "focus pressed inside a restored note shell: leaves that shell, opens a live note next to it" \
  '[ $rc = 0 ] && ! calls_like pane close && called $(open_args w7:p9 --focus)'
reset; mkdir -p "$tmp/state"; echo "w7:p9 term_old" > "$tmp/state/w7.pane"; pane_get Notes term_restored
run focus HERDR_PANE_ID=w7:p2 HERDR_WORKSPACE_ID=w7; rc=$?
check "focus from the agent with a restored note shell: closes it and opens a live note focused" \
  '[ $rc = 0 ] && called pane close w7:p9 && called $(open_args w7:p2 --focus)'

# 9. One run per workspace at a time.
reset; mkdir -p "$tmp/state"; : > "$tmp/state/w7.lock"
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)"; rc=$?
check "lock held: exits 0 and calls nothing" '[ $rc = 0 ] && [ ! -s "$tmp/calls" ] && [ -f "$tmp/state/w7.lock" ]'
touch -t 202001010000 "$tmp/state/w7.lock"
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)"; rc=$?
check "lock left by a killed run: taken over" '[ $rc = 0 ] && called $(open_args w7:p2 --no-focus) && [ ! -e "$tmp/state/w7.lock" ]'

# 10. No vim: nothing is opened (the pane would only flash and close).
reset; mkdir "$tmp/novim"
for t in bash env mkdir chmod find rm cat; do ln -s "$(command -v "$t")" "$tmp/novim/$t"; done
: > "$tmp/calls"
env PATH="$tmp/novim" HERDR_BIN_PATH="$tmp/bin/herdr" FAKE_CALLS="$tmp/calls" FAKE_DIR="$tmp/fake" HERDR_PLUGIN_STATE_DIR="$tmp/state" \
  XDG_DATA_HOME="$tmp/data" HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)" "$tmp/novim/bash" "$script" open > "$tmp/out" 2>&1; rc=$?
check "no vim: exits 1 and opens nothing" '[ $rc = 1 ] && said "vim is not on PATH" && ! calls_like plugin pane open'

# 11. Inputs that are not what Herdr sends.
reset
run open HERDR_PLUGIN_EVENT_JSON='{"event":"pane_created","data":{"type":"pane_created","pane_id":"w7:p2","workspace_id":"w7"}}'; rc=$?
check "other event: exits 0 and calls nothing" '[ $rc = 0 ] && [ ! -s "$tmp/calls" ]'
run open HERDR_PLUGIN_EVENT_JSON='{"event":"pane_agent_detected","data":{"type":"pane_agent_detected","workspace_id":"w7","pane_id":"w7:p2"}}'; rc=$?
check "agent_detected in an unknown shape: exits 1 and says so" '[ $rc = 1 ] && said "in a shape this plugin does not know" && [ ! -s "$tmp/calls" ]'
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 '../w7')"; rc=$?
check "workspace id with a path in it: refused, no file" '[ $rc = 1 ] && said "no usable workspace" && [ ! -s "$tmp/calls" ] && [ ! -e "$tmp/data" ]'
run open HERDR_PLUGIN_EVENT_JSON="$(ev 'w7:p2 x' w7)"; rc=$?
check "pane id with a space in it: refused" '[ $rc = 1 ] && said "no usable workspace" && [ ! -s "$tmp/calls" ]'
run open HERDR_PLUGIN_EVENT_JSON="$(ev W_7-a:p_2 W_7-a)"; rc=$?
check "ids with upper case, _ and - pass" '[ $rc = 0 ] && calls_like plugin pane open'
run toggle HERDR_PANE_ID=w7:p2; rc=$?
check "toggle without a workspace: refused" '[ $rc = 1 ] && said "no usable workspace" && [ ! -s "$tmp/calls" ]'
run toggle HERDR_WORKSPACE_ID=w7; rc=$?
check "toggle without a pane: refused" '[ $rc = 1 ] && said "no usable workspace" && [ ! -s "$tmp/calls" ]'
run open HERDR_PLUGIN_EVENT_JSON="$(ev w7:p2 w7)" HERDR_PLUGIN_STATE_DIR=; rc=$?
check "no state dir: refused" '[ $rc = 1 ] && said "no usable workspace" && [ ! -s "$tmp/calls" ]'
run bogus; rc=$?
check "unknown mode: usage error" '[ $rc = 2 ] && said "usage: notes.sh open|toggle|focus" && [ ! -s "$tmp/calls" ]'

# 12. edit.sh starts vim on the note with the autosave script and no swap file.
cat > "$tmp/bin/vim" <<'FAKE'
#!/usr/bin/env bash
printf '%s\t' "$@" > "$FAKE_CALLS"
umask > "$FAKE_CALLS.umask"
FAKE
(umask 022; env PATH="$tmp/bin:$PATH" FAKE_CALLS="$tmp/calls" HERDR_PLUGIN_ROOT="$here/.." WORKSPACE_NOTE="$tmp/n.md" bash "$here/../edit.sh"); rc=$?
check "edit: vim -n -S notes.vim -- <note>" '[ $rc = 0 ] && [ "$(cat "$tmp/calls")" = "$(printf -- "-n\t-S\t%s\t--\t%s\t" "$here/../notes.vim" "$tmp/n.md")" ]'
check "edit: vim creates the note readable by the user only (umask 077)" '[ "$(cat "$tmp/calls.umask")" = 0077 ]'
: > "$tmp/calls"
env PATH="$tmp/bin:$PATH" FAKE_CALLS="$tmp/calls" HERDR_PLUGIN_ROOT="$here/.." bash "$here/../edit.sh" > "$tmp/out" 2>&1; rc=$?
check "edit: refuses to start without a note" '[ $rc != 0 ] && said WORKSPACE_NOTE && [ ! -s "$tmp/calls" ]'

# 13. notes.vim writes what is typed while still in insert mode, before vim is killed.
# vim runs with -N like a user's (a vimrc makes it nocompatible) and without terminal
# queries (t_u7 / t_RV / ...): under `script` on CI their replies arrived as keystrokes.
# A timer quits vim with :qa! 800 ms after the keys, so only the autosave can have written.
real_vim="$(PATH="${PATH#"$tmp/bin:"}" command -v vim)"
if [ -n "$real_vim" ] && command -v script >/dev/null && command -v timeout >/dev/null; then
  typed() { # typed <vim script> <file>
    local cmd
    cmd="$real_vim -n -u NONE -N --cmd 'set ttimeoutlen=10 t_u7= t_RV= t_RF= t_RB=' -S '$1' -c 'call timer_start(700, {-> writefile(split(execute(\"messages\"), \"\\n\") + [\"mode=\" . mode()], \"$2.msgs\")})' -c 'call timer_start(800, {-> execute(\"qa!\")})' -c 'call timer_start(100, {-> feedkeys(\"igoal\", \"t\")})' -- '$2'"
    if script --version >/dev/null 2>&1; then
      timeout 20 script -qec "$cmd" "$2.screen" > /dev/null 2>&1 < /dev/null
    else
      timeout 20 script -q "$2.screen" sh -c "$cmd" > /dev/null 2>&1 < /dev/null
    fi
  }
  typed "$here/../notes.vim" "$tmp/typed.md"
  : > "$tmp/empty.vim"
  typed "$tmp/empty.vim" "$tmp/control.md"
  check "autosave: insert-mode typing is on disk when vim is killed" '[ "$(cat "$tmp/typed.md" 2>/dev/null)" = goal ]' ||
    { echo "--- typed.md: [$(cat "$tmp/typed.md" 2>&1)]"; echo "--- vim messages:"; cat "$tmp/typed.md.msgs" 2>&1; echo "--- screen:"; tr -cd '[:print:]\n' < "$tmp/typed.md.screen" | tail -5; }
  check "autosave control: without notes.vim nothing is written" '[ ! -s "$tmp/control.md" ]'

  # Another program rewrites the note, then the user types and vim re-checks the file:
  # the typing must still reach the disk, with no W11/W12 prompt swallowing it.
  ( cd "$tmp" && printf 'old\n' > ext.md &&
    cmd="$real_vim -n -u NONE -N --cmd 'set ttimeoutlen=10 t_u7= t_RV= t_RF= t_RB=' -S '$here/../notes.vim' -c 'call timer_start(100, {-> writefile([\"external\"], \"ext.md\")})' -c 'call timer_start(500, {-> feedkeys(\"Ityped \", \"t\")})' -c 'call timer_start(700, {-> execute(\"checktime\")})' -c 'call timer_start(800, {-> feedkeys(\"more\", \"t\")})' -c 'call timer_start(1100, {-> execute(\"qa!\")})' -- ext.md" &&
    if script --version >/dev/null 2>&1; then timeout 20 script -qec "$cmd" /dev/null; else timeout 20 script -q /dev/null sh -c "$cmd"; fi ) > /dev/null 2>&1 < /dev/null
  check "autosave after a change on disk: typing is saved, nothing waits at a prompt" '[ "$(cat "$tmp/ext.md")" = "typed moreold" ]'

  # After the autosave the buffer counts as saved, so a plain :q closes the note (no E37).
  # q.md exists, so the save takes the temp-file path (a new note is saved by vim itself).
  ( cd "$tmp" && rm -f modified && printf 'x\n' > q.md &&
    cmd="$real_vim -n -u NONE -N --cmd 'set ttimeoutlen=10 t_u7= t_RV= t_RF= t_RB=' -S '$here/../notes.vim' -c 'call timer_start(100, {-> feedkeys(\"inote\\<Esc>\", \"t\")})' -c 'call timer_start(500, {-> writefile([&modified], \"modified\")})' -c 'call timer_start(700, {-> execute(\"qa!\")})' -- q.md" &&
    if script --version >/dev/null 2>&1; then timeout 20 script -qec "$cmd" /dev/null; else timeout 20 script -q /dev/null sh -c "$cmd"; fi ) > /dev/null 2>&1 < /dev/null
  check "autosave: the buffer counts as saved after typing" '[ "$(cat "$tmp/q.md")" = notex ] && [ "$(cat "$tmp/modified" 2>/dev/null)" = 0 ]'

  # :wq on an existing note after typing: no W12 prompt (vim's own write would see the
  # autosave as a change on disk), no temp file left. vim_run records the screen.
  vim_run() { # vim_run <dir> <vim args...>: run vim in <dir> under a pty, screen to <dir>/screen
    local d="$1" cmd; shift
    cmd="$real_vim -n -u NONE -N --cmd 'set ttimeoutlen=10 t_u7= t_RV= t_RF= t_RB=' -S '$here/../notes.vim' $*"
    if script --version >/dev/null 2>&1; then (cd "$d" && timeout 20 script -qec "$cmd" screen)
    else (cd "$d" && timeout 20 script -q screen sh -c "$cmd"); fi > /dev/null 2>&1 < /dev/null
  }
  mkdir "$tmp/wq" && printf 'old\n' > "$tmp/wq/n.md"
  vim_run "$tmp/wq" "-c 'call timer_start(100, {-> feedkeys(\"inote\\<Esc>:wq\\r\", \"t\")})' -c 'call timer_start(1000, {-> execute(\"qa!\")})' -- n.md"
  check ":wq after typing: saved, no W12 prompt, no temp file" \
    '[ "$(cat "$tmp/wq/n.md")" = noteold ] && ! command -p grep -aq "really want to write" "$tmp/wq/screen" && [ ! -e "$tmp/wq/n.md.tmp" ]'

  # A note that did not exist: after the first autosave a file check (focus back,
  # :checktime) must not stop at W13 "created after editing started".
  mkdir "$tmp/new"
  vim_run "$tmp/new" "-c 'call timer_start(100, {-> feedkeys(\"itest memo\\<Esc>\", \"t\")})' -c 'call timer_start(400, {-> execute(\"checktime\")})' -c 'call timer_start(500, {-> writefile([mode()], \"mode\")})' -c 'call timer_start(700, {-> execute(\"qa!\")})' -- n.md"
  check "new note, then a file check: saved, vim is not waiting at a prompt" \
    '[ "$(cat "$tmp/new/n.md")" = "test memo" ] && [ "$(cat "$tmp/new/mode" 2>/dev/null)" = n ]'

  # :wq as the very first save of a new note (BufWriteCmd takes the first-write path).
  mkdir "$tmp/neww"
  vim_run "$tmp/neww" "-c 'autocmd! workspace_notes TextChanged,TextChangedI,TextChangedP' -c 'call timer_start(100, {-> feedkeys(\"inote\\<Esc>:wq\\r\", \"t\")})' -c 'call timer_start(800, {-> writefile([], \"stuck\")})' -c 'call timer_start(1000, {-> execute(\"qa!\")})' -- n.md"
  check ":wq as the first save of a new note: saved and quit" '[ "$(cat "$tmp/neww/n.md")" = note ] && [ ! -e "$tmp/neww/stuck" ]'

  # The file appears before the first keystroke: still no W13, the pane's text is written,
  # and a write autocmd from the user's vimrc does not run on the first write.
  mkdir "$tmp/appear"
  vim_run "$tmp/appear" "-c 'autocmd BufWritePre * call writefile([\"ran\"], \"hook\")' -c 'call timer_start(100, {-> writefile([\"other\"], \"n.md\")})' -c 'call timer_start(300, {-> feedkeys(\"itest\\<Esc>\", \"t\")})' -c 'call timer_start(500, {-> execute(\"checktime\")})' -c 'call timer_start(600, {-> writefile([mode()], \"mode\")})' -c 'call timer_start(800, {-> execute(\"qa!\")})' -- n.md"
  check "file created before the first keystroke: the pane's text wins, no prompt" \
    '[ "$(cat "$tmp/appear/n.md")" = test ] && [ "$(cat "$tmp/appear/mode" 2>/dev/null)" = n ]'
  check "first write of a new note: the user's BufWritePre does not run" '[ ! -e "$tmp/appear/hook" ]'

  # After that first write, later saves take the temp-file path: a change on disk then
  # typing must not stop at W12 (vim's own write would).
  mkdir "$tmp/later"
  vim_run "$tmp/later" "-c 'call timer_start(100, {-> feedkeys(\"ia\\<Esc>\", \"t\")})' -c 'call timer_start(300, {-> writefile([\"other\"], \"n.md\")})' -c 'call timer_start(500, {-> feedkeys(\"ib\\<Esc>\", \"t\")})' -c 'call timer_start(700, {-> writefile([mode()], \"mode\")})' -c 'call timer_start(900, {-> execute(\"qa!\")})' -- n.md"
  check "new note, saved once, changed on disk, typed again: saved, no prompt" \
    '[ "$(cat "$tmp/later/n.md")" = ba ] && [ "$(cat "$tmp/later/mode" 2>/dev/null)" = n ]'

  # A write that fails leaves the note on disk as it was and says so.
  mkdir -p "$tmp/fail/n.md.tmp" && printf 'old\n' > "$tmp/fail/n.md"
  vim_run "$tmp/fail" "-c 'call timer_start(100, {-> feedkeys(\"inew\\<Esc>\", \"t\")})' -c 'call timer_start(300, {-> writefile([\"other\"], \"n.md\")})' -c 'call timer_start(500, {-> execute(\"checktime\")})' -c 'call timer_start(700, {-> writefile(split(execute(\"messages\"), \"\\n\") + [\"line1=\" . getline(1)], \"msgs\")})' -c 'call timer_start(900, {-> execute(\"qa!\")})' -- n.md"
  check "failed write: the note on disk is not cut short and the error is shown" \
    '[ "$(cat "$tmp/fail/n.md")" = other ] && command -p grep -q "workspace-notes: not saved" "$tmp/fail/msgs"'
  check "failed write, then a change on disk: the unsaved text stays in the buffer" 'command -p grep -qx "line1=newold" "$tmp/fail/msgs"'
else
  echo "skip autosave: needs vim, script and timeout"
fi

exit $fail
