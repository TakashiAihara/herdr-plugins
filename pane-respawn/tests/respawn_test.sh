#!/usr/bin/env bash
# Runs the pane-respawn binary (built with cargo build --release) against a fake herdr that
# records every call and answers pane get / split / focus / close / run from files each case
# sets up.
set -u
unset HERDR_PANE_ID HERDR_WORKSPACE_ID HERDR_PLUGIN_EVENT_JSON HERDR_PLUGIN_CONFIG_DIR TMUX TMUX_PANE
export EDITOR=false VISUAL=false
here="$(cd "$(dirname "$0")" && pwd)"
bin="$here/../target/release/pane-respawn"
[ -x "$bin" ] || { echo "FAIL build first: cargo build --release (no $bin)"; exit 1; }
tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"

cat > "$tmp/bin/herdr" <<'FAKE'
#!/usr/bin/env bash
printf '%s\t' "$@" >> "$FAKE_CALLS"; echo >> "$FAKE_CALLS"
case "$1 $2" in
  "pane get") [ -e "$FAKE_DIR/get.err" ] && { echo '{"error":{"code":"server_busy"}}' >&2; exit 1; }
    cat "$FAKE_DIR/get.$3" 2>/dev/null && exit 0
    echo '{"error":{"code":"pane_not_found","message":"pane not found"}}' >&2; exit 1 ;;
  "pane split") [ -e "$FAKE_DIR/split.fail" ] && { echo '{"error":{"code":"x"}}' >&2; exit 1; }
    [ -e "$FAKE_DIR/split.fail_naming" ] && { echo '{"error":{"code":"pane_busy","pane_id":"w1:p7"}}' >&2; exit 1; }
    [ -e "$FAKE_DIR/split.garbled" ] && { echo 'ok'; exit 0; }
    printf '{"id":"cli:pane:split","result":{"pane":{"agent_status":"unknown","cwd":"/x","focused":false,"pane_id":"%s","tab_id":"w1:t1","workspace_id":"w1"},"type":"pane_info"}}\n' \
      "$(cat "$FAKE_DIR/split.id" 2>/dev/null || echo w1:p9)" ;;
  "pane focus") [ -e "$FAKE_DIR/focus.fail" ] && { echo '{"error":{"code":"x"}}' >&2; exit 1; }
    [ -e "$FAKE_DIR/focusleft.fail" ] && [ "$6" = left ] && { echo '{"error":{"code":"x"}}' >&2; exit 1; }
    printf '{"id":"cli:pane:focus","result":{"focus":{"changed":true,"focused_pane_id":"%s"}}}\n' "$(cat "$FAKE_DIR/focus.to" 2>/dev/null || echo w1:p9)" ;;
  "pane close") [ -e "$FAKE_DIR/close.$3.fail_gone" ] && { rm -f "$FAKE_DIR/get.$3"; echo '{"error":{"code":"timeout"}}' >&2; exit 1; }
    [ -e "$FAKE_DIR/close.$3.fail_unknown" ] && { : > "$FAKE_DIR/get.err"; echo '{"error":{"code":"timeout"}}' >&2; exit 1; }
    [ -e "$FAKE_DIR/close.$3.fail" ] && { echo '{"error":{"code":"x"}}' >&2; exit 1; }
    echo '{"id":"cli:pane:close","result":{"type":"ok"}}' ;;
  "pane run") [ -e "$FAKE_DIR/run.fail" ] && { echo '{"error":{"code":"x"}}' >&2; exit 1; }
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
no_run() { ! command -p grep -q "^pane	run	" "$tmp/calls"; }
# said <text>: the text is on stderr (stdout is checked to stay empty separately).
said() { command -p grep -qF -- "$1" "$tmp/out"; }
silent() { [ ! -s "$tmp/out" ] && [ ! -s "$tmp/stdout" ]; }

# pane_get <session-json-or-empty> [cwd] [foreground_cwd] [agent]: the reply for pane get w1:p2.
pane_get() {
  local sess="$1" cwd="${2:-/work/dir}" fg="${3-${2:-/work/dir}}" agent="${4:-claude}"
  printf '{"id":"cli:pane:get","result":{"pane":{"agent":"%s",%s"agent_status":"working","cwd":"%s","focused":true,"foreground_cwd":"%s","pane_id":"w1:p2","tab_id":"w1:t1","terminal_id":"term_1","workspace_id":"w1"},"type":"pane_info"}}\n' \
    "$agent" "$sess" "$cwd" "$fg" > "$tmp/fake/get.w1:p2"
}
# claude_session <id> [agent] [kind]
claude_session() { printf '"agent_session":{"agent":"%s","kind":"%s","source":"herdr:%s","value":"%s"},' "${2:-claude}" "${3:-id}" "${2:-claude}" "$1"; }

reset() { rm -rf "$tmp/fake" "$tmp/config" "$tmp/state"; mkdir -p "$tmp/fake" "$tmp/config"; }
# run [VAR=value...]: runs the action on the focused pane w1:p2 with a fresh calls log.
run() {
  : > "$tmp/calls"
  env PATH="$tmp/bin:$PATH" HERDR_BIN_PATH="$tmp/bin/herdr" FAKE_CALLS="$tmp/calls" FAKE_DIR="$tmp/fake" \
    HERDR_PLUGIN_CONFIG_DIR="$tmp/config" HERDR_PLUGIN_STATE_DIR="$tmp/state" HERDR_PANE_ID=w1:p2 "$@" "$bin" > "$tmp/stdout" 2> "$tmp/out"
}
refused_early() { [ "$rc" = 1 ] && [ "$(ncalls)" = 0 ]; }
refused_after_get() { [ "$rc" = 1 ] && [ "$(ncalls)" = 1 ] && called pane get w1:p2; }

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
check "respawn: prints nothing when all goes well" 'silent'

# 2. The directory is the one claude runs in, not the shell's.
reset; pane_get "$(claude_session abc-123)" /home/u /work/claude
run; rc=$?
check "cwd: the new pane starts where claude runs" '[ $rc = 0 ] && called pane split w1:p2 --direction right --cwd /work/claude'
reset; printf '{"id":"cli:pane:get","result":{"pane":{"agent":"claude",%s"cwd":"/home/u","pane_id":"w1:p2"},"type":"pane_info"}}\n' "$(claude_session abc-123)" > "$tmp/fake/get.w1:p2"
run; rc=$?
check "cwd: without foreground_cwd the pane's cwd is used" '[ $rc = 0 ] && called pane split w1:p2 --direction right --cwd /home/u'
reset; pane_get "$(claude_session abc-123)" /home/u ""
run; rc=$?
check "cwd: an empty foreground_cwd falls back to the pane's cwd" '[ $rc = 0 ] && called pane split w1:p2 --direction right --cwd /home/u'
reset; printf '{"id":"cli:pane:get","result":{"pane":{"agent":"claude",%s"cwd":"/home/u","foreground_cwd":"","pane_id":"w1:p2","tokens":{"foreground_cwd":"/elsewhere","cwd":"/elsewhere"}},"type":"pane_info"}}\n' "$(claude_session abc-123)" > "$tmp/fake/get.w1:p2"
run; rc=$?
check "cwd: same-named keys in the pane's tokens are not read" '[ $rc = 0 ] && called pane split w1:p2 --direction right --cwd /home/u'
reset; printf '{"id":"cli:pane:get","result":{"pane":{"active":true,"agent":"claude",%s"cwd":"/home/u","pane_id":"w1:p2"},"type":"pane_info"}}\n' "$(claude_session abc-123)" > "$tmp/fake/get.w1:p2"
run; rc=$?
check "a pane field sorting before agent does not matter" '[ $rc = 0 ] && called pane split w1:p2 --direction right --cwd /home/u'

# 3. The resume command comes from config.json; a bad one stops before anything changes.
reset; pane_get "$(claude_session abc-123)"
printf '{\n  "resume": "my-resume {id}"\n}\n' > "$tmp/config/config.json"
run; rc=$?
check "config: the configured command is typed" '[ $rc = 0 ] && called pane run w1:p9 "my-resume abc-123"'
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
check "config: an escaped line break (\\n) is refused" 'refused_early && said "control character"'
reset; pane_get "$(claude_session abc-123)"
printf '{"resume": "claude --resume {id}\nrm -rf x"}' > "$tmp/config/config.json"
run; rc=$?
check "config: a raw line break in the command is refused" 'refused_early && said "not valid JSON"'
reset; pane_get "$(claude_session abc-123)"
printf '{"resume": "claude --resume {id} --model "opus""}' > "$tmp/config/config.json"
run; rc=$?
check "config: an unescaped quote (invalid JSON) is refused, not cut short" 'refused_early && said "not valid JSON"'
reset; pane_get "$(claude_session abc-123)"
printf '{"other": {"resume": "evil {id}"}}' > "$tmp/config/config.json"
run; rc=$?
check "config: a resume key inside a nested object is not read" '[ $rc = 0 ] && called pane run w1:p9 "claude --resume abc-123"'
reset; pane_get "$(claude_session abc-123)"
printf '{"resume": "claude --resume {id} --x\\u0009y"}' > "$tmp/config/config.json"
run; rc=$?
check "config: a tab, escaped or not, is refused" 'refused_early && said "control character"'
reset; pane_get "$(claude_session abc-123)"
printf '{"resume": "claude --continue"}' > "$tmp/config/config.json"
run; rc=$?
check "config: a command without {id} is refused" 'refused_early && said "{id}"'
reset; pane_get "$(claude_session abc-123)"
printf '{"resume": 5}' > "$tmp/config/config.json"
run; rc=$?
check "config: a resume that is not a string is refused" 'refused_early && said "not a string"'

# 4. Panes that cannot be respawned are left alone, with the reason on stderr.
reset; printf '{"id":"cli:pane:get","result":{"pane":{"agent":"claude",%s"pane_id":"w1:p2"},"type":"pane_info"}}\n' "$(claude_session abc-123)" > "$tmp/fake/get.w1:p2"
run; rc=$?
check "no directory: refused after reading the pane" 'refused_after_get && said "no working directory"'
reset; pane_get "$(claude_session abc-123)" '/work/a\"b'
run; rc=$?
check "escaped directory: the JSON escape is decoded" '[ $rc = 0 ] && called pane split w1:p2 --direction right --cwd "/work/a\"b"'
reset; pane_get ""
run; rc=$?
check "no session: refused after reading the pane" 'refused_after_get && said "no Claude Code session"'
reset; pane_get "$(claude_session abc-123 devin)"
run; rc=$?
check "another agent's session: refused" 'refused_after_get && said "no Claude Code session"'
reset; pane_get "$(claude_session abc-123)" /work/dir /work/dir shell
run; rc=$?
check "claude no longer the pane's agent: refused" 'refused_after_get && said "no Claude Code session"'
reset; pane_get "$(claude_session abc-123 claude path)"
run; rc=$?
check "a session that is not an id: refused" 'refused_after_get && said "no Claude Code session"'
reset; pane_get "$(claude_session 'abc;touch x')"
run; rc=$?
check "unsafe id: refused before it reaches a shell" 'refused_after_get && said "session id"'
reset; pane_get "$(claude_session -abc)"
run; rc=$?
check "an id starting with '-': refused" 'refused_after_get && said "session id"'
reset
run; rc=$?
check "pane get fails: refused" 'refused_after_get && said "pane get w1:p2 failed" && said "pane_not_found"'
reset; pane_get "$(claude_session abc-123)"
: > "$tmp/calls"
env PATH="$tmp/bin:$PATH" HERDR_BIN_PATH="$tmp/bin/herdr" FAKE_CALLS="$tmp/calls" FAKE_DIR="$tmp/fake" \
  HERDR_PLUGIN_CONFIG_DIR="$tmp/config" HERDR_PLUGIN_STATE_DIR="$tmp/state" "$bin" > "$tmp/stdout" 2> "$tmp/out"; rc=$?
check "no focused pane: exits 1 and calls nothing" 'refused_early && said "HERDR_PANE_ID"'
reset; pane_get "$(claude_session abc-123)"
run HERDR_PANE_ID=--help; rc=$?
check "a pane id starting with '-': exits 1 and calls nothing" 'refused_early && said "HERDR_PANE_ID"'

# 5. Failures along the way never leave the same session running twice.
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/split.fail"
run; rc=$?
check "split fails: exits 1 after get and split only" '[ $rc = 1 ] && [ "$(ncalls)" = 2 ] && said "could not split"'
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/split.fail_naming"
run; rc=$?
check "split fails naming a pane: exits 1 after get and split only" '[ $rc = 1 ] && [ "$(ncalls)" = 2 ]'
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/split.garbled"
run; rc=$?
check "split reply unreadable: exits 1 after get and split only" '[ $rc = 1 ] && [ "$(ncalls)" = 2 ] && said "split of w1:p2"'
reset; pane_get "$(claude_session abc-123)"; echo w1:p2 > "$tmp/fake/split.id"
run; rc=$?
check "split answers with the old pane's id: exits 1 after get and split only" '[ $rc = 1 ] && [ "$(ncalls)" = 2 ]'
reset; pane_get "$(claude_session abc-123)"; echo '-x' > "$tmp/fake/split.id"
run; rc=$?
check "split answers with an id starting with '-': exits 1 after get and split only" '[ $rc = 1 ] && [ "$(ncalls)" = 2 ]'
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/close.w1:p2.fail"
run; rc=$?
check "close fails, old pane still there: exits 1" '[ $rc = 1 ] && said "could not close w1:p2"'
check "close fails, old pane still there: looks the old pane up again" '[ "$(command -p grep -c "^pane	get	w1:p2	$" "$tmp/calls")" = 2 ]'
b=$(line_of pane focus --pane w1:p9 --direction left); u=$(line_of pane close w1:p9); c=$(line_of pane close w1:p2)
check "close fails, old pane still there: focus goes back, then the new pane is closed" '[ -n "$c" ] && [ -n "$b" ] && [ -n "$u" ] && [ "$c" -lt "$b" ] && [ "$b" -lt "$u" ]'
check "close fails, old pane still there: nothing is resumed" 'no_run && [ "$(ncalls)" = 7 ]'
check "close fails, old pane still there: no rollback step is reported as failed" '! said "could not move the focus back" && ! said "either"'
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/close.w1:p2.fail"; : > "$tmp/fake/focusleft.fail"
run; rc=$?
check "close fails and the focus cannot go back: says so, still closes the new pane" '[ $rc = 1 ] && no_run && called pane close w1:p9 && said "could not move the focus back to w1:p2"'
b=$(line_of pane focus --pane w1:p9 --direction left); u=$(line_of pane close w1:p9)
check "close fails and the focus cannot go back: the focus was tried before the close" '[ -n "$b" ] && [ -n "$u" ] && [ "$b" -lt "$u" ]'
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/close.w1:p2.fail"; : > "$tmp/fake/close.w1:p9.fail"
run; rc=$?
check "close fails twice: exits 1, says the new pane stayed, resumes nothing" '[ $rc = 1 ] && no_run && said "could not close the new pane w1:p9 either"'
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/close.w1:p2.fail_unknown"
run; rc=$?
check "close fails and the old pane cannot be looked up: treated as still there" '[ $rc = 1 ] && no_run && called pane close w1:p9'
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/close.w1:p2.fail_gone"
run; rc=$?
check "close reports an error but the pane is gone: the respawn completes" '[ $rc = 0 ] && called pane run w1:p9 "claude --resume abc-123" && ! called pane close w1:p9 && said "the pane is gone"'
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/focus.fail"
run; rc=$?
check "focus fails: the respawn still completes and says so" '[ $rc = 0 ] && called pane close w1:p2 && called pane run w1:p9 "claude --resume abc-123" && said "could not move the focus"'
reset; pane_get "$(claude_session abc-123)"; echo w1:p5 > "$tmp/fake/focus.to"
run; rc=$?
check "focus lands elsewhere: the respawn still completes and says so" '[ $rc = 0 ] && called pane close w1:p2 && called pane run w1:p9 "claude --resume abc-123" && said "did not land on w1:p9" && said "w1:p5"'
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/run.fail"
run; rc=$?
check "run fails: exits 1 and gives the command to type in the new pane" '[ $rc = 1 ] && called pane close w1:p2 && said "w1:p9, a plain shell" && said "run it there: claude --resume abc-123" && said "\"code\":\"x\""'

# 6. One run per pane at a time.
reset; pane_get "$(claude_session abc-123)"
run; rc=$?
check "lock: a finished run leaves no lock behind" '[ $rc = 0 ] && [ -d "$tmp/state" ] && [ -z "$(ls -A "$tmp/state")" ]'
reset; pane_get "$(claude_session abc-123)"; mkdir -p "$tmp/state"; : > "$tmp/state/w1_p2.lock"
run; rc=$?
check "lock: a respawn of the same pane already running: exits 1, calls nothing" 'refused_early && said "already running"'
check "lock: the other run's lock is left alone" '[ -e "$tmp/state/w1_p2.lock" ]'
reset; pane_get "$(claude_session abc-123)"; mkdir -p "$tmp/state"; : > "$tmp/state/w1_p2.lock"
touch -t 202001010000 "$tmp/state/w1_p2.lock"
run; rc=$?
check "lock: a lock left by a killed run is taken over" '[ $rc = 0 ] && called pane run w1:p9 "claude --resume abc-123" && [ ! -e "$tmp/state/w1_p2.lock" ]'
reset; pane_get "$(claude_session abc-123)"; : > "$tmp/fake/split.fail"
run; rc=$?
check "lock: a failed run releases the lock too" '[ $rc = 1 ] && [ -z "$(ls -A "$tmp/state")" ]'
reset; pane_get "$(claude_session abc-123)"; mkdir -p "$tmp/state"; : > "$tmp/state/w1_p3.lock"
run; rc=$?
check "lock: another pane's lock does not block" '[ $rc = 0 ] && called pane run w1:p9 "claude --resume abc-123"'

# 7. Which herdr is called, and when the binary acts at all.
mkdir -p "$tmp/wrongbin"
printf '#!/bin/sh\necho WRONG >> "$FAKE_CALLS"\nexit 1\n' > "$tmp/wrongbin/herdr"; chmod +x "$tmp/wrongbin/herdr"
reset; pane_get "$(claude_session abc-123)"
run PATH="$tmp/wrongbin:$PATH"; rc=$?
check "HERDR_BIN_PATH is the herdr that is called" '[ $rc = 0 ] && ! command -p grep -q WRONG "$tmp/calls" && called pane run w1:p9 "claude --resume abc-123"'
reset; pane_get "$(claude_session abc-123)"
run HERDR_BIN_PATH=; rc=$?
check "without HERDR_BIN_PATH the herdr on PATH is called" '[ $rc = 0 ] && called pane run w1:p9 "claude --resume abc-123"'
reset; pane_get "$(claude_session abc-123)"
printf '{"resume": "x {id} y {id}"}' > "$tmp/config/config.json"
run; rc=$?
check "every {id} in the command is replaced" '[ $rc = 0 ] && called pane run w1:p9 "x abc-123 y abc-123"'
for arg in --help respawn; do
  reset; pane_get "$(claude_session abc-123)"; : > "$tmp/calls"
  env PATH="$tmp/bin:$PATH" HERDR_BIN_PATH="$tmp/bin/herdr" FAKE_CALLS="$tmp/calls" FAKE_DIR="$tmp/fake" \
    HERDR_PLUGIN_CONFIG_DIR="$tmp/config" HERDR_PLUGIN_STATE_DIR="$tmp/state" HERDR_PANE_ID=w1:p2 "$bin" "$arg" > "$tmp/stdout" 2> "$tmp/out"; rc=$?
  check "an argument ($arg) does nothing: exits 1, calls nothing" 'refused_early && said "usage"'
done

exit $fail
