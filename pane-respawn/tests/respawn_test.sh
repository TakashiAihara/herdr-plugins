#!/usr/bin/env bash
# Runs respawn.sh against a fake herdr that records every call and answers pane get /
# split / focus / close / run from files each case sets up.
set -u
unset HERDR_PANE_ID HERDR_WORKSPACE_ID HERDR_PLUGIN_EVENT_JSON HERDR_PLUGIN_CONFIG_DIR TMUX TMUX_PANE
export EDITOR=false VISUAL=false
here="$(cd "$(dirname "$0")" && pwd)"
script="$here/../respawn.sh"
tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"

cat > "$tmp/bin/herdr" <<'FAKE'
#!/usr/bin/env bash
printf '%s\t' "$@" >> "$FAKE_CALLS"; echo >> "$FAKE_CALLS"
case "$1 $2" in
  "pane get") cat "$FAKE_DIR/get.$3" 2>/dev/null && exit 0
    echo '{"error":{"code":"pane_not_found","message":"pane not found"}}'; exit 1 ;;
  "pane split") [ -e "$FAKE_DIR/split.fail" ] && { echo '{"error":{"code":"x"}}'; exit 1; }
    [ -e "$FAKE_DIR/split.fail_naming" ] && { echo '{"error":{"code":"pane_busy","pane_id":"w1:p2"}}'; exit 1; }
    [ -e "$FAKE_DIR/split.garbled" ] && { echo 'ok'; exit 0; }
    echo '{"id":"cli:pane:split","result":{"pane":{"agent_status":"unknown","cwd":"/x","focused":false,"pane_id":"w1:p9","tab_id":"w1:t1","workspace_id":"w1"},"type":"pane_info"}}' ;;
  "pane focus") [ -e "$FAKE_DIR/focus.fail" ] && { echo '{"error":{"code":"x"}}'; exit 1; }
    printf '{"id":"cli:pane:focus","result":{"focus":{"changed":true,"focused_pane_id":"%s"}}}\n' "$(cat "$FAKE_DIR/focus.to" 2>/dev/null || echo w1:p9)" ;;
  "pane close") [ -e "$FAKE_DIR/close.$3.fail" ] && { echo '{"error":{"code":"x"}}'; exit 1; }
    echo '{"id":"cli:pane:close","result":{"type":"ok"}}' ;;
  "pane run") [ -e "$FAKE_DIR/run.fail" ] && { echo '{"error":{"code":"x"}}'; exit 1; }
    echo '{"id":"cli:pane:run","result":{"type":"ok"}}' ;;
  *) echo "fake herdr: unexpected call: $*" >&2; exit 64 ;;
esac
exit 0
FAKE
chmod +x "$tmp/bin/herdr"

fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; return 1; fi; }
# called <args...>: herdr was called with exactly these arguments.
called() { command -p grep -qxF -- "$(printf '%s\t' "$@")" "$tmp/calls"; }
# line_of <args...>: the line number of that exact call, empty when it was not made.
line_of() { command -p grep -nxF -- "$(printf '%s\t' "$@")" "$tmp/calls" | cut -d: -f1; }
ncalls() { command -p grep -c . "$tmp/calls"; }
said() { command -p grep -qF -- "$1" "$tmp/out"; }

# pane_get <session-json-or-empty> [cwd] [foreground_cwd]: the reply for pane get w1:p2.
pane_get() {
  local sess="$1" cwd="${2:-/work/dir}" fg="${3:-${2:-/work/dir}}"
  printf '{"id":"cli:pane:get","result":{"pane":{"agent":"claude",%s"agent_status":"working","cwd":"%s","focused":true,"foreground_cwd":"%s","pane_id":"w1:p2","tab_id":"w1:t1","terminal_id":"term_1","workspace_id":"w1"},"type":"pane_info"}}\n' \
    "$sess" "$cwd" "$fg" > "$tmp/fake/get.w1:p2"
}
claude_session() { printf '"agent_session":{"agent":"%s","kind":"id","source":"herdr:%s","value":"%s"},' "${2:-claude}" "${2:-claude}" "$1"; }

reset() { rm -rf "$tmp/fake" "$tmp/config"; mkdir -p "$tmp/fake" "$tmp/config"; }
# run [VAR=value...]: runs the action on the focused pane w1:p2 with a fresh calls log.
run() {
  : > "$tmp/calls"
  env PATH="$tmp/bin:$PATH" HERDR_BIN_PATH="$tmp/bin/herdr" FAKE_CALLS="$tmp/calls" FAKE_DIR="$tmp/fake" \
    HERDR_PLUGIN_CONFIG_DIR="$tmp/config" HERDR_PANE_ID=w1:p2 "$@" bash "$script" > "$tmp/out" 2>&1
}

# 1. A Claude pane: split it, move the focus onto the new pane, close the old one, then
# type the resume command into the new one, in that order.
reset; pane_get "$(claude_session 7fd9be5c-b566-4ad3-a63e-b160f2f8b66e)"
run; rc=$?
check "respawn: exits 0" '[ $rc = 0 ]'
check "respawn: splits the focused pane in its directory" 'called pane split w1:p2 --direction right --cwd /work/dir'
check "respawn: moves the focus onto the new pane" 'called pane focus --pane w1:p2 --direction right'
check "respawn: closes the old pane" 'called pane close w1:p2'
check "respawn: types the default resume command into the new pane" 'called pane run w1:p9 "claude --resume 7fd9be5c-b566-4ad3-a63e-b160f2f8b66e"'
s=$(line_of pane split w1:p2 --direction right --cwd /work/dir); f=$(line_of pane focus --pane w1:p2 --direction right)
c=$(line_of pane close w1:p2); r=$(line_of pane run w1:p9 "claude --resume 7fd9be5c-b566-4ad3-a63e-b160f2f8b66e")
check "respawn: split, focus, close, run in that order" '[ -n "$s" ] && [ -n "$f" ] && [ -n "$c" ] && [ -n "$r" ] && [ "$s" -lt "$f" ] && [ "$f" -lt "$c" ] && [ "$c" -lt "$r" ]'
check "respawn: makes no other call (get, split, focus, close, run)" '[ "$(ncalls)" = 5 ]'

# 2. The directory is the one claude runs in, not the shell's.
reset; pane_get "$(claude_session abc-123)" /home/u /work/claude
run
check "cwd: the new pane starts where claude runs" 'called pane split w1:p2 --direction right --cwd /work/claude'
reset; printf '{"id":"cli:pane:get","result":{"pane":{"agent":"claude",%s"cwd":"/home/u","pane_id":"w1:p2"},"type":"pane_info"}}\n' "$(claude_session abc-123)" > "$tmp/fake/get.w1:p2"
run; rc=$?
check "cwd: without foreground_cwd the pane's cwd is used" '[ $rc = 0 ] && called pane split w1:p2 --direction right --cwd /home/u'

# 3. The resume command comes from config.json.
reset; pane_get "$(claude_session abc-123)"
printf '{\n  "resume": "my-resume {id}"\n}\n' > "$tmp/config/config.json"
run; rc=$?
check "config: exits 0" '[ $rc = 0 ]'
check "config: the configured command is typed" 'called pane run w1:p9 "my-resume abc-123"'
reset; pane_get "$(claude_session abc-123)"
printf '{"resume": "claude --resume {id} --model \\"opus\\" --x a\\\\b"}' > "$tmp/config/config.json"
run; rc=$?
check "config: \\\" and \\\\ in the command are unescaped" '[ $rc = 0 ] && called pane run w1:p9 "claude --resume abc-123 --model \"opus\" --x a\\b"'
reset; pane_get "$(claude_session abc-123)"
printf '{"projects": "~/x"}' > "$tmp/config/config.json"
run; rc=$?
check "config: a config.json without resume uses the default" '[ $rc = 0 ] && called pane run w1:p9 "claude --resume abc-123"'
reset; pane_get "$(claude_session abc-123)"
printf '{"resume": "claude --resume {id}\\nrm -rf x"}' > "$tmp/config/config.json"
run; rc=$?
check "config: another escape (\\n) is refused before anything changes" '[ $rc = 1 ] && [ "$(ncalls)" -le 1 ] && ! called pane split w1:p2 --direction right --cwd /work/dir && said "resume"'
reset; pane_get "$(claude_session abc-123)"
printf '{"resume": "claude --continue"}' > "$tmp/config/config.json"
run; rc=$?
check "config: a command without {id} is refused" '[ $rc = 1 ] && ! called pane split w1:p2 --direction right --cwd /work/dir && said "{id}"'

reset; pane_get "$(claude_session abc-123)"
printf '{"resume": 5}' > "$tmp/config/config.json"
run; rc=$?
check "config: a resume that is not a string is refused" '[ $rc = 1 ] && ! called pane split w1:p2 --direction right --cwd /work/dir && said "not a string"'

# 4. Panes that cannot be respawned are left alone, with the reason on stderr.
reset; printf '{"id":"cli:pane:get","result":{"pane":{"agent":"claude",%s"pane_id":"w1:p2"},"type":"pane_info"}}\n' "$(claude_session abc-123)" > "$tmp/fake/get.w1:p2"
run; rc=$?
check "no directory: exits 1 without a split" '[ $rc = 1 ] && [ "$(ncalls)" = 1 ] && said "no working directory"'
reset; pane_get "$(claude_session abc-123)" '/work/a\\"b'
run; rc=$?
check "escaped directory: refused without a split" '[ $rc = 1 ] && [ "$(ncalls)" = 1 ] && said "backslash"'
reset; pane_get ""
run; rc=$?
check "no session: exits 1" '[ $rc = 1 ]'
check "no session: nothing is split" '! called pane split w1:p2 --direction right --cwd /work/dir'
check "no session: says why" 'said "no Claude Code session"'
reset; pane_get "$(claude_session abc-123 devin)"
run; rc=$?
check "other agent: exits 1 without a split" '[ $rc = 1 ] && ! called pane split w1:p2 --direction right --cwd /work/dir && said "no Claude Code session"'
reset; pane_get "$(claude_session 'abc;touch x')"
run; rc=$?
check "unsafe id: refused before it reaches a shell" '[ $rc = 1 ] && ! called pane split w1:p2 --direction right --cwd /work/dir && said "session id"'
reset
run; rc=$?
check "pane get fails: exits 1 without a split" '[ $rc = 1 ] && [ "$(ncalls)" = 1 ] && said "pane_not_found"'
reset; pane_get "$(claude_session abc-123)"
: > "$tmp/calls"
env PATH="$tmp/bin:$PATH" HERDR_BIN_PATH="$tmp/bin/herdr" FAKE_CALLS="$tmp/calls" FAKE_DIR="$tmp/fake" \
  HERDR_PLUGIN_CONFIG_DIR="$tmp/config" bash "$script" > "$tmp/out" 2>&1; rc=$?
check "no focused pane: exits 1 and calls nothing" '[ $rc = 1 ] && [ "$(ncalls)" = 0 ]'

# 5. Failures along the way never leave the same session running twice.
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/split.fail"
run; rc=$?
check "split fails: exits 1, the old pane stays" '[ $rc = 1 ] && ! called pane close w1:p2 && ! called pane run w1:p9 "claude --resume abc-123"'
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/split.fail_naming"
run; rc=$?
check "split fails naming a pane: exits 1, nothing is closed or typed" '[ $rc = 1 ] && [ "$(ncalls)" = 2 ]'
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/split.garbled"
run; rc=$?
check "split reply unreadable: exits 1, the old pane stays" '[ $rc = 1 ] && ! called pane close w1:p2 && said "split"'
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/close.w1:p2.fail"
run; rc=$?
check "close fails: exits 1" '[ $rc = 1 ]'
check "close fails: the new pane is closed again" 'called pane close w1:p9'
check "close fails: nothing is resumed" '! called pane run w1:p9 "claude --resume abc-123"'
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/focus.fail"
run; rc=$?
check "focus fails: the respawn still completes" '[ $rc = 0 ] && called pane close w1:p2 && called pane run w1:p9 "claude --resume abc-123"'
check "focus fails: says so" 'said "focus"'
reset; pane_get "$(claude_session abc-123)"; echo w1:p5 > "$tmp/fake/focus.to"
run; rc=$?
check "focus lands elsewhere: completes and says so" '[ $rc = 0 ] && called pane run w1:p9 "claude --resume abc-123" && said "focus"'
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/run.fail"
run; rc=$?
check "run fails: exits 1 and says the new pane is a plain shell" '[ $rc = 1 ] && called pane close w1:p2 && said "w1:p9"'

exit $fail
