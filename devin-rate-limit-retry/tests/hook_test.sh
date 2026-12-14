#!/usr/bin/env bash
# Runs hook.sh against a fake herdr (canned screen, records every call), a fake date
# (fixed clock) and a fake sleep (records the delay and returns at once), then waits
# for the detached retry to finish before reading what was sent.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
hook="$here/../hook.sh"
tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"

cat > "$tmp/bin/herdr" <<'FAKE'
#!/usr/bin/env bash
printf '%s\t' "$@" >> "$FAKE_CALLS"; echo >> "$FAKE_CALLS"
case "$1 $2" in
  "pane read") [ "$4 $5 $6 $7" = "--source visible --lines 40" ] && cat "$FAKE_SCREEN" 2>/dev/null ;;
  "agent prompt") [ "$5 $6 $7 $8 $9 ${10} ${11}" = "--wait --until working --until blocked --timeout 20000" ] || exit 2
    # FAKE_SEND_FAIL=<code>: stalled / timeout fail after the text went in (recorded),
    # every other code fails before anything is sent, as herdr does.
    case "${FAKE_SEND_FAIL:-}" in
      '') ;;
      agent_prompt_stalled|timeout) printf '%s\t%s\n' "$3" "$4" >> "$FAKE_SENT"; printf '{"error":{"code":"%s","message":"x"}}\n' "$FAKE_SEND_FAIL"; exit 1 ;;
      # herdr 0.9.5 prints server_not_running on stderr, agent_not_found on stdout.
      server_not_running) printf '{"error":{"code":"%s","message":"x"}}\n' "$FAKE_SEND_FAIL" >&2; exit 1 ;;
      no_json) printf '%s\t%s\n' "$3" "$4" >> "$FAKE_SENT"; echo "connection reset" >&2; exit 1 ;;
      *) printf '{"error":{"code":"%s","message":"x"}}\n' "$FAKE_SEND_FAIL"; exit 1 ;;
    esac
    printf '%s\t%s\n' "$3" "$4" >> "$FAKE_SENT" ;;
esac
FAKE
cat > "$tmp/bin/date" <<'FAKE'
#!/usr/bin/env bash
[ "$*" = "-u +%s" ] || { echo "fake date: unexpected args: $*" >&2; exit 2; }
echo "$FAKE_NOW"
FAKE
cat > "$tmp/bin/sleep" <<'FAKE'
#!/usr/bin/env bash
echo "$1" >> "$FAKE_SLEPT"
[ -n "${FAKE_SLEEP_SWAP:-}" ] && cp "$FAKE_SLEEP_SWAP" "$FAKE_SCREEN"
[ -n "${FAKE_SLEEP_RM:-}" ] && rm -f "$FAKE_SCREEN"
[ -n "${FAKE_SLEEP_REAL:-}" ] && command -p sleep "$FAKE_SLEEP_REAL"
exit 0
FAKE
chmod +x "$tmp/bin/herdr" "$tmp/bin/date" "$tmp/bin/sleep"

# day 20433 since the epoch (a fixed day); at() turns HH:MM:SS that day into epoch seconds.
day=$((20433 * 86400))
at() { local h m s; IFS=: read -r h m s <<< "$1"; echo $((day + 10#$h * 3600 + 10#$m * 60 + 10#$s)); }

msg='Reached free model rate limit. Upgrade to Max for higher limits, or switch to a different model. Your limit will reset in 24 seconds (at 07:16 UTC). Send a message to retry'
screen_with() {
  # $1: lines between the error and the cwd line, $2: prompt line, $3: error body
  printf '%s\n' \
    ' ✓ Edited ./notes.md +1 -1' \
    '' \
    ' ▲ Something went wrong' \
    "   ${3:-$msg}" \
    "$1" \
    ' ● ~/work/example' \
    '──────────────────────────────────────────────── Some session title ─' \
    "${2:-❭ Ask Devin to build features, fix bugs, or work on your code}" \
    '────────────────────────────────────────────────────────────────────' \
    'SWE-2.1 Max · bypass                                     ctrl+o to expand edits'
}
limited="$(screen_with '')"
wrapped="$(printf '%s\n' "$limited" | sed 's/higher limits, or switch/higher limits, or\n   switch/; s/(at 07:16/(at\n   07:16/')"
stale="$(screen_with "$(printf '%s\n' '' ' ✓ Read ./notes.md' '' ' The note now says what the limit is.' '')")"
typed="$(screen_with '' '❭ please also fix the test')"
working="$(screen_with '' '❭ Guide Devin while it works')"
other_error="$(screen_with '' '' 'Network error: connection reset. Send a message to retry')"
next_limit="$(printf '%s\n' "$limited" | sed 's/at 07:16 UTC/at 08:16 UTC/')"
# fold N: the limit message split over N indented lines, as a narrow pane shows it.
fold_msg() { printf '%s\n' "$msg" | awk -v n="$1" '{ prev = -1; for (i = 1; i <= NF; i++) { k = int((i - 1) * n / NF); printf "%s%s", (k != prev ? (prev < 0 ? "   " : "\n   ") : " "), $i; prev = k } print "" }'; }
folded() { printf '%s\n' ' ▲ Something went wrong' "$(fold_msg "$1")" '' ' ● ~/work/example' '──── t ─' '❭ Ask Devin to build features, fix bugs, or work on your code' '────' 'SWE-2.1 Max'; }
typed_below_old="$(printf '%s\n' "$limited" "$typed")"
no_cwd="$(printf '%s\n' "$limited" | sed '/● ~\/work\/example/s/.*/ The note now says what the limit is./')"
top_no_title="$(printf '%s\n' "$limited" | sed '1,3d')"
other_limit="$(printf '%s\n' "$limited" | sed 's/Reached free model rate limit/Reached daily usage limit/')"
crlf="$(printf '%s\n' "$limited" | sed "s/\$/$(printf '\r')/")"
text='Rate limit reset; continue where you left off. (sent by the herdr plugin devin-rate-limit-retry)'

fail=0
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1: $2"; fail=1; }

ev() { printf '{"event":"pane_agent_status_changed","data":{"type":"pane_agent_status_changed","pane_id":"%s","workspace_id":"w9","agent_status":"%s","agent":"%s"%s}}' "$1" "$2" "$3" "${4:-}"; }

reset_state() { rm -rf "$tmp/state"; mkdir -p "$tmp/state"; : > "$tmp/sent"; : > "$tmp/slept"; : > "$tmp/calls"; }
# run JSON SCREEN NOW: runs the hook, then waits (up to 5 s) for its detached retry to
# end. The hook creates $state/wait-* before it starts the retry and the retry removes
# it when it ends, so no wait-* file left means nothing is still running.
run() {
  printf '%s\n' "$2" > "$tmp/screen"
  PATH="$tmp/bin:$PATH" HERDR_PLUGIN_EVENT_JSON="$1" HERDR_BIN_PATH="$tmp/bin/herdr" HERDR_PLUGIN_STATE_DIR="$tmp/state" \
    FAKE_SCREEN="$tmp/screen" FAKE_SENT="$tmp/sent" FAKE_SLEPT="$tmp/slept" FAKE_CALLS="$tmp/calls" FAKE_NOW="$3" \
    "$BASH" "$hook" 2> "$tmp/err"
  rc=$?
  wait_retry
}
wait_retry() {
  local i
  for ((i = 0; i < 50; i++)); do
    [[ -z "$(find "$tmp/state" -name 'wait-*' 2>/dev/null)" ]] && return
    command -p sleep 0.1
  done
  fail "retry still running after 5 s" "$(ls "$tmp/state")"
}
sent() { cat "$tmp/sent"; }
slept() { paste -sd, "$tmp/slept"; }
check() {
  local name="$1" json="$2" screen="$3" now="$4" want_sent="$5" want_slept="$6"
  reset_state
  run "$json" "$screen" "$now"
  if [[ "$(sent)" == "$want_sent" && "$(slept)" == "$want_slept" && "$rc" == 0 ]]; then pass "$name"
  else fail "$name" "want sent [$want_sent] slept [$want_slept] rc 0, got [$(sent)] [$(slept)] rc $rc"; fi
}

one=$'w9:p1\t'"$text"
check "done devin on the limit waits until the reset and sends once" "$(ev w9:p1 done devin)" "$limited" "$(at 07:15:36)" "$one" "84"
check "idle devin on the limit is retried too" "$(ev w9:p1 idle devin)" "$limited" "$(at 07:15:36)" "$one" "84"
check "labels after the fields do not matter" "$(ev w9:p1 done devin ',"state_labels":{"done":"x"}')" "$limited" "$(at 07:15:36)" "$one" "84"
check "working devin is left alone" "$(ev w9:p1 working devin)" "$limited" "$(at 07:15:36)" "" ""
check "blocked devin is left alone" "$(ev w9:p1 blocked devin)" "$limited" "$(at 07:15:36)" "" ""
check "another agent is left alone" "$(ev w9:p1 done claude)" "$limited" "$(at 07:15:36)" "" ""
check "a limit message wrapped over several lines still counts" "$(ev w9:p1 done devin)" "$wrapped" "$(at 07:15:36)" "$one" "84"
check "an old limit message with output below it is left alone" "$(ev w9:p1 done devin)" "$stale" "$(at 07:15:36)" "" ""
check "text typed into the prompt is left alone" "$(ev w9:p1 done devin)" "$typed" "$(at 07:15:36)" "" ""
check "a prompt that says devin is working is left alone" "$(ev w9:p1 done devin)" "$working" "$(at 07:15:36)" "" ""
check "another error that also says send a message is left alone" "$(ev w9:p1 done devin)" "$other_error" "$(at 07:15:36)" "" ""
check "a limit without its Something went wrong line is left alone" "$(ev w9:p1 done devin)" "${limited/ ▲ Something went wrong/ ✓ Done}" "$(at 07:15:36)" "" ""
check "a typed prompt below an old copy of the screen is left alone" "$(ev w9:p1 done devin)" "$typed_below_old" "$(at 07:15:36)" "" ""
check "an old limit message with one line of output below it is left alone" "$(ev w9:p1 done devin)" "$no_cwd" "$(at 07:15:36)" "" ""
check "a limit message at the top of the screen without its title is left alone" "$(ev w9:p1 done devin)" "$top_no_title" "$(at 07:15:36)" "" ""
check "a limit message folded over 9 lines still counts" "$(ev w9:p1 done devin)" "$(folded 9)" "$(at 07:15:36)" "$one" "84"
check "a block of 10 lines above the prompt is not searched for the title" "$(ev w9:p1 done devin)" "$(folded 10)" "$(at 07:15:36)" "" ""
check "another limit that also gives a reset time is left alone" "$(ev w9:p1 done devin)" "$other_limit" "$(at 07:15:36)" "" ""
check "CR at the end of each line is ignored" "$(ev w9:p1 done devin)" "$crlf" "$(at 07:15:36)" "$one" "84"
check "a reset 30 min ago is retried in 60 s" "$(ev w9:p1 done devin)" "$limited" "$(at 07:46:00)" "$one" "60"
check "a reset 15 h ago (a message left on screen) is retried in 60 s" "$(ev w9:p1 done devin)" "$limited" "$(at 22:16:00)" "$one" "60"
check "a reset 6 h ahead is waited for" "$(ev w9:p1 done devin)" "$limited" "$(at 01:16:00)" "$one" "$((21600 + 60))"
check "a reset 6 h and 1 s ahead is read as past and retried in 60 s" "$(ev w9:p1 done devin)" "$limited" "$(at 01:15:59)" "$one" "60"
check "a reset just past midnight UTC is the next day" "$(ev w9:p1 done devin)" "${limited/at 07:16/at 00:00}" "$(at 23:59:50)" "$one" "70"
check "a reset at 23:59 seen just after midnight is past" "$(ev w9:p1 done devin)" "${limited/at 07:16/at 23:59}" "$(at 00:00:10)" "$one" "60"
check "a trace ID between the reset time and the last sentence still counts" "$(ev w9:p1 done devin)" "${limited/UTC). Send/UTC). (trace ID: 6b1a0661000000005cfa198f7328b316). Send}" "$(at 07:15:36)" "$one" "84"
check "a placeholder cut short with … still counts as an empty prompt" "$(ev w9:p1 done devin)" "$(screen_with '' '❭ Ask Devin to build features, fix bugs, or work on your…')" "$(at 07:15:36)" "$one" "84"
check "a placeholder cut after its first words still counts" "$(ev w9:p1 done devin)" "$(screen_with '' '❭ Ask Devin to build…')" "$(at 07:15:36)" "$one" "84"
check "typed text that starts like the placeholder and is cut with … is left alone" "$(ev w9:p1 done devin)" "$(screen_with '' '❭ Ask Devin to fix the failing test and then…')" "$(at 07:15:36)" "" ""
check "a start of the placeholder without … is left alone" "$(ev w9:p1 done devin)" "$(screen_with '' '❭ Ask Devin to build features')" "$(at 07:15:36)" "" ""
check "a placeholder cut before its first words is left alone" "$(ev w9:p1 done devin)" "$(screen_with '' '❭ Ask Devin…')" "$(at 07:15:36)" "" ""
check "typed text cut short with … is left alone" "$(ev w9:p1 done devin)" "$(screen_with '' '❭ please also fix the test and then…')" "$(at 07:15:36)" "" ""
check "a placeholder with other text after it is left alone" "$(ev w9:p1 done devin)" "$(screen_with '' '❭ Ask Devin to build features, fix bugs, or work on your code x')" "$(at 07:15:36)" "" ""
check "nested agent without a top-level one is ignored" '{"event":"x","data":{"type":"pane_agent_status_changed","pane_id":"w9:p1","workspace_id":"w9","agent_status":"done","state_labels":{"agent":"devin"}}}' "$limited" "$(at 07:15:36)" "" ""
check "empty event is ignored" "" "$limited" "$(at 07:15:36)" "" ""

reset_state
run "$(ev w9:p1 done devin)" "$limited" "$(at 07:15:36)"
run "$(ev w9:p1 idle devin)" "$limited" "$(at 07:20:00)"
run "$(ev w9:p1 done devin)" "$limited" "$(at 07:40:00)"
if [[ "$(sent)" == "$one" && "$(slept)" == "84" ]]; then pass "later events for the same limit message send nothing"; else fail "same message" "got [$(sent)] [$(slept)]"; fi

run "$(ev w9:p1 done devin)" "$next_limit" "$(at 08:15:00)"
if [[ "$(sent)" == "$one"$'\n'"$one" && "$(slept)" == "84,120" ]]; then pass "the next limit message (a later reset) is retried again"; else fail "next message" "got [$(sent)] [$(slept)]"; fi

: > "$tmp/sent"
run "$(ev w9:p2 done devin)" "$limited" "$(at 07:15:36)"
if [[ "$(sent)" == $'w9:p2\t'"$text" ]]; then pass "another pane's claim does not block this pane"; else fail "other pane" "got [$(sent)]"; fi

reset_state
printf '%s\n' "$working" > "$tmp/resumed"
printf '%s\n' "$limited" > "$tmp/screen"
FAKE_SLEEP_SWAP="$tmp/resumed" run "$(ev w9:p1 done devin)" "$limited" "$(at 07:15:36)"
if [[ -z "$(sent)" && "$(slept)" == "84" ]]; then pass "a pane resumed by hand during the wait gets nothing"; else fail "resumed" "got [$(sent)] [$(slept)]"; fi

reset_state
printf '%s\n' "$next_limit" > "$tmp/other"
FAKE_SLEEP_SWAP="$tmp/other" run "$(ev w9:p1 done devin)" "$limited" "$(at 07:15:36)"
if [[ -z "$(sent)" ]]; then pass "a different limit message on screen after the wait gets nothing"; else fail "changed message" "got [$(sent)]"; fi

reset_state
now=$(at 09:00:00)
for t in 1 2 3; do mkdir "$tmp/state/sent-w9_p1-$((now - t))"; done
run "$(ev w9:p1 done devin)" "${limited/at 07:16/at 09:10}" "$now"
if [[ -z "$(sent)" && -z "$(slept)" ]]; then pass "a fourth retry within an hour is not started"; else fail "cap" "got [$(sent)] [$(slept)] $(ls "$tmp/state")"; fi
perl -e 'utime(time-61*60, time-61*60, $ARGV[0])' "$tmp/state/sent-w9_p1-$((now - 1))"
run "$(ev w9:p1 done devin)" "${limited/at 07:16/at 09:10}" "$now"
if [[ "$(sent)" == "$one" ]]; then pass "a claim older than an hour does not count toward the cap"; else fail "cap window" "got [$(sent)] $(ls "$tmp/state")"; fi

reset_state
now=$(at 22:00:00)
run "$(ev w9:p1 done devin)" "$limited" "$now"
run "$(ev w9:p1 idle devin)" "$limited" "$((now + 5 * 3600))"
if [[ "$(sent)" == "$one" ]]; then pass "the same message still on screen 20 h after its reset is not sent again"; else fail "same message later" "got [$(sent)] [$(slept)]"; fi

reset_state
printf '%s\n' "$limited" > "$tmp/screen"
PATH="$tmp/bin:$PATH" HERDR_PLUGIN_EVENT_JSON="$(ev w9:p1 done devin)" HERDR_BIN_PATH="$tmp/bin/herdr" HERDR_PLUGIN_STATE_DIR="$tmp/state" \
  FAKE_SCREEN="$tmp/screen" FAKE_SENT="$tmp/sent" FAKE_SLEPT="$tmp/slept" FAKE_CALLS="$tmp/calls" FAKE_NOW="$(at 07:15:36)" FAKE_SLEEP_REAL=5 \
  "$BASH" "$hook"
for ((i = 0; i < 30; i++)); do w=$(ps -eo pid=,args= | command -p awk -v h="$hook" '$0 ~ h" --wait" && $0 !~ /awk/ {print $1; exit}'); [[ -n "$w" ]] && break; command -p sleep 0.1; done
# A reboot signals every process; the wait's own sleep dies with it, so bash runs its trap.
[[ -n "$w" ]] && { kill -TERM "$w"; pkill -TERM -P "$w"; }
for ((i = 0; i < 30; i++)); do kill -0 "$w" 2>/dev/null || break; command -p sleep 0.1; done
if [[ -n "$w" ]] && ! kill -0 "$w" 2>/dev/null && [[ -f "$tmp/state/wait-sent-w9_p1-0716" && -z "$(sent)" ]]; then pass "a wait stopped by SIGTERM keeps its marker"; else fail "sigterm" "pid [$w] $(ls "$tmp/state")"; fi
run "$(ev w9:p1 done devin)" "$limited" "$(at 07:15:36 | command -p awk '{print $1 + 84 + 121}')"
if [[ "$(sent)" == "$one" ]]; then pass "the next event after it is overdue re-arms it"; else fail "sigterm rearm" "got [$(sent)] $(ls "$tmp/state")"; fi

reset_state
FAKE_SLEEP_RM=1 run "$(ev w9:p1 done devin)" "$limited" "$(at 07:15:36)"
if [[ -z "$(sent)" && -z "$(find "$tmp/state" -name 'sent-*')" ]]; then pass "a screen read that fails after the wait gives the claim back"; else fail "read fail" "got [$(sent)] $(ls "$tmp/state")"; fi

reset_state
target=$(at 07:16:00)
mkdir "$tmp/state/sent-w9_p1-0716"; echo "$((target + 60))" > "$tmp/state/wait-sent-w9_p1-0716"
run "$(ev w9:p1 done devin)" "$limited" "$((target + 60 + 121))"
if [[ "$(sent)" == "$one" ]]; then pass "a wait marker 2 min past its end (a killed wait) is re-armed"; else fail "dead wait" "got [$(sent)] $(ls "$tmp/state")"; fi
reset_state
mkdir "$tmp/state/sent-w9_p1-0716"; echo "$((target + 60))" > "$tmp/state/wait-sent-w9_p1-0716"
run "$(ev w9:p1 done devin)" "$limited" "$((target + 60 + 120))" &
command -p sleep 1; rm -f "$tmp/state/wait-sent-w9_p1-0716"; wait
if [[ -z "$(sent)" && -z "$(slept)" ]]; then pass "a wait marker 2 min past its end exactly is still a live wait"; else fail "live wait" "got [$(sent)] [$(slept)]"; fi

reset_state
now=$(at 07:15:36)
printf '%s\n' "$limited" > "$tmp/screen"
PATH="$tmp/bin:$PATH" HERDR_PLUGIN_EVENT_JSON="$(ev w9:p1 done devin)" HERDR_BIN_PATH="$tmp/bin/herdr" HERDR_PLUGIN_STATE_DIR="$tmp/state" \
  FAKE_SCREEN="$tmp/screen" FAKE_SENT="$tmp/sent" FAKE_SLEPT="$tmp/slept" FAKE_CALLS="$tmp/calls" FAKE_NOW="$now" FAKE_SLEEP_REAL=2 \
  "$BASH" "$hook"
run "$(ev w9:p1 idle devin)" "$limited" "$((now + 84 + 120))"
if [[ "$(sent)" == "$one" ]]; then pass "an event while the wait runs (up to 2 min past its end) does not re-arm it"; else fail "live wait marker" "got [$(sent)] [$(slept)]"; fi

reset_state
run "$(ev w9:p1 done devin)" "${limited/ ● ~\/work\/example/ ✱ Did you know}" "$(at 07:15:36)"
if [[ -z "$(sent)" && "$(cat "$tmp/err")" == "w9:p1: a rate limit message is on screen but its layout was not recognized" ]]; then pass "an unrecognized layout around a limit message is logged"; else fail "log" "got [$(sent)] err [$(cat "$tmp/err")]"; fi
run "$(ev w9:p1 done devin)" "$stale" "$(at 07:15:36)"
if [[ -z "$(cat "$tmp/err")" ]]; then pass "an old limit message scrolled up is not logged"; else fail "no log" "err [$(cat "$tmp/err")]"; fi

reset_state
reset_state
run "$(ev w9:p1 done devin)" "$limited" "$(at 07:15:36)"
if command -p grep -qx 'w9:p1: sent the retry for the reset at 07:16 UTC' "$tmp/state/retry.log"; then pass "a confirmed retry is logged"; else fail "sent log" "$(cat "$tmp/state/retry.log")"; fi

for code in agent_prompt_stalled timeout no_json agent_send_keys_failed; do
  reset_state
  FAKE_SEND_FAIL=$code run "$(ev w9:p1 done devin)" "$limited" "$(at 07:15:36)"
  want="$one"; [[ $code == agent_send_keys_failed ]] && want=""
  logged=$code; [[ $code == no_json ]] && logged=unknown
  if [[ "$(sent)" == "$want" && -d "$tmp/state/sent-w9_p1-0716" ]] && command -p grep -q "^w9:p1: the retry may have been sent but was not confirmed ($logged); check the pane: " "$tmp/state/retry.log"; then pass "$code keeps the claim and is logged"; else fail "$code" "got [$(sent)] $(ls "$tmp/state") $(cat "$tmp/state/retry.log")"; fi
  run "$(ev w9:p1 done devin)" "$limited" "$(at 07:15:40)"
  if [[ "$(sent)" == "$want" && "$(slept)" == "84" ]]; then pass "after $code the next event for that message starts no second wait"; else fail "$code resend" "got [$(sent)] [$(slept)]"; fi
done
for code in agent_blocked agent_not_found server_not_running; do
  reset_state
  FAKE_SEND_FAIL=$code run "$(ev w9:p1 done devin)" "$limited" "$(at 07:15:36)"
  if [[ -z "$(sent)" && -z "$(find "$tmp/state" -name 'sent-*')" ]] && command -p grep -q "^w9:p1: the retry was not sent ($code): " "$tmp/state/retry.log"; then pass "$code gives the claim back and is logged"; else fail "$code" "got [$(sent)] $(ls "$tmp/state") $(cat "$tmp/state/retry.log")"; fi
  run "$(ev w9:p1 done devin)" "$limited" "$(at 07:15:40)"
  if [[ "$(sent)" == "$one" ]]; then pass "after $code the next event for that message retries"; else fail "$code retry" "got [$(sent)]"; fi
done

reset_state
printf '%s\n' "$limited" > "$tmp/screen"
start=$(perl -MTime::HiRes=time -e 'printf "%.3f", time')
PATH="$tmp/bin:$PATH" HERDR_PLUGIN_EVENT_JSON="$(ev w9:p1 done devin)" HERDR_BIN_PATH="$tmp/bin/herdr" HERDR_PLUGIN_STATE_DIR="$tmp/state" \
  FAKE_SCREEN="$tmp/screen" FAKE_SENT="$tmp/sent" FAKE_SLEPT="$tmp/slept" FAKE_CALLS="$tmp/calls" FAKE_NOW="$(at 07:15:36)" FAKE_SLEEP_REAL=2 \
  "$BASH" "$hook" > "$tmp/out" 2>&1
end=$(perl -MTime::HiRes=time -e 'printf "%.3f", time')
if perl -e 'exit !($ARGV[1] - $ARGV[0] < 1)' "$start" "$end" && [[ -z "$(sent)" ]]; then pass "the hook returns before the wait ends"; else fail "detach" "took $start..$end sent [$(sent)]"; fi
wait_retry
if [[ "$(sent)" == "$one" ]]; then pass "the detached wait sends after the hook returned"; else fail "detached send" "got [$(sent)]"; fi

reset_state
mkdir -p "$tmp/state/sent-w8_p3-50" "$tmp/state/sent-w8_p4-60"
perl -e 'utime(time-25*3600, time-25*3600, $ARGV[0]); utime(time-23*3600, time-23*3600, $ARGV[1])' "$tmp/state/sent-w8_p3-50" "$tmp/state/sent-w8_p4-60"
run "$(ev w9:p1 done devin)" "$limited" "$(at 07:15:36)"
if [[ ! -e "$tmp/state/sent-w8_p3-50" && -d "$tmp/state/sent-w8_p4-60" ]]; then pass "a 25 h old claim is swept, a 23 h old one kept"; else fail "sweep" "$(ls "$tmp/state")"; fi

empty_body='The model ended its turn without a response. Send a message to continue.'
empty_screen="$(screen_with '' '' "$empty_body")"
empty_screen="${empty_screen/Something went wrong/Model returned no response}"
etext='The model returned no response; continue where you left off. (sent by the herdr plugin devin-rate-limit-retry)'
eone=$'w9:p1\t'"$etext"
check "a no-response stop is retried after 60 s with its own message" "$(ev w9:p1 done devin)" "$empty_screen" "$(at 07:15:36)" "$eone" "60"
check "a no-response message folded over two lines still counts" "$(ev w9:p1 idle devin)" "${empty_screen/response. Send/response.$'\n'   Send}" "$(at 07:15:36)" "$eone" "60"
empty_stale="$(screen_with "$(printf '%s\n' '' ' ✓ Read ./notes.md' '')" '' "$empty_body")"
empty_stale="${empty_stale/Something went wrong/Model returned no response}"
check "an old no-response message with output below it is left alone" "$(ev w9:p1 done devin)" "$empty_stale" "$(at 07:15:36)" "" ""
check "a trace ID inside the no-response message still counts" "$(ev w9:p1 done devin)" "${empty_screen/response. Send/response. (trace ID: 6b1a). Send}" "$(at 07:15:36)" "$eone" "60"
check "a no-response stop with text typed into the prompt is left alone" "$(ev w9:p1 done devin)" "${empty_screen/❭ Ask Devin to build features, fix bugs, or work on your code/❭ please also fix the test}" "$(at 07:15:36)" "" ""
check "another message under the no-response title is left alone" "$(ev w9:p1 done devin)" "${empty_screen/Send a message to continue./Send a message to retry.}" "$(at 07:15:36)" "" ""
check "the no-response body under the Something went wrong title is left alone" "$(ev w9:p1 done devin)" "$(screen_with '' '' "$empty_body")" "$(at 07:15:36)" "" ""

reset_state
for t in 1 2 3 4; do run "$(ev w9:p1 done devin)" "$empty_screen" "$(at 07:15:36)"; done
if [[ "$(sent)" == "$eone"$'\n'"$eone"$'\n'"$eone" && "$(slept)" == "60,60,60" && -z "$(find "$tmp/state" -name 'sent-w9_p1-empty')" ]] && command -p grep -qx 'w9:p1: sent the retry for the no-response message' "$tmp/state/retry.log"; then pass "a no-response message still live after each retry is sent again, at most 3 times an hour"; else fail "empty repeat" "got [$(sent)] [$(slept)] $(ls "$tmp/state")"; fi
run "$(ev w9:p1 done devin)" "$limited" "$(at 07:15:36)"
if [[ "$(sent)" == "$eone"$'\n'"$eone"$'\n'"$eone"$'\n'"$one" ]]; then pass "no-response retries do not count toward the rate-limit cap"; else fail "separate caps" "got [$(sent)] $(ls "$tmp/state")"; fi
reset_state
now=$(at 09:00:00)
for t in 1 2 3; do mkdir "$tmp/state/sent-w9_p1-$((now - t))"; done
run "$(ev w9:p1 done devin)" "$empty_screen" "$now"
if [[ "$(sent)" == "$eone" ]]; then pass "rate-limit retries do not count toward the no-response cap"; else fail "separate caps 2" "got [$(sent)] $(ls "$tmp/state")"; fi

reset_state
printf '%s\n' "$limited" > "$tmp/swapped"
FAKE_SLEEP_SWAP="$tmp/swapped" run "$(ev w9:p1 done devin)" "$empty_screen" "$(at 07:15:36)"
if [[ -z "$(sent)" ]]; then pass "a no-response wait that finds a rate-limit message sends nothing"; else fail "empty to limit" "got [$(sent)]"; fi
reset_state
printf '%s\n' "$empty_screen" > "$tmp/swapped"
FAKE_SLEEP_SWAP="$tmp/swapped" run "$(ev w9:p1 done devin)" "$limited" "$(at 07:15:36)"
if [[ -z "$(sent)" ]]; then pass "a rate-limit wait that finds a no-response message sends nothing"; else fail "limit to empty" "got [$(sent)]"; fi

reset_state
printf '%s\n' "$working" > "$tmp/resumed"
FAKE_SLEEP_SWAP="$tmp/resumed" run "$(ev w9:p1 done devin)" "$empty_screen" "$(at 07:15:36)"
run "$(ev w9:p1 done devin)" "$empty_screen" "$(at 07:20:00)"
if [[ "$(sent)" == "$eone" && "$(slept)" == "60,60" ]] && command -p grep -qx 'w9:p1: no-response message gone after the wait, nothing sent' "$tmp/state/retry.log"; then pass "a no-response message gone after the wait frees the claim for the next stop"; else fail "empty gone" "got [$(sent)] [$(slept)] $(ls "$tmp/state")"; fi

reset_state
FAKE_SEND_FAIL=timeout run "$(ev w9:p1 done devin)" "$empty_screen" "$(at 07:15:36)"
if [[ "$(sent)" == "$eone" && ! -e "$tmp/state/sent-w9_p1-empty" && -n "$(find "$tmp/state" -name 'sent-w9_p1-e[0-9]*')" ]]; then pass "an unconfirmed no-response retry spends its claim"; else fail "empty timeout" "got [$(sent)] $(ls "$tmp/state")"; fi
run "$(ev w9:p1 done devin)" "${empty_screen/❭ Ask Devin to build features, fix bugs, or work on your code/❭ Rate limit reset; continue}" "$(at 07:20:00)"
if [[ "$(sent)" == "$eone" ]]; then pass "after an unconfirmed no-response retry, text left in the prompt stops a second one"; else fail "empty timeout typed" "got [$(sent)]"; fi
reset_state
FAKE_SEND_FAIL=agent_not_found run "$(ev w9:p1 done devin)" "$empty_screen" "$(at 07:15:36)"
if [[ -z "$(sent)" && -z "$(find "$tmp/state" -name 'sent-*')" ]]; then pass "a no-response retry refused by herdr gives the claim back"; else fail "empty giveback" "got [$(sent)] $(ls "$tmp/state")"; fi

reset_state
run "$(ev w9:p1 done devin)" "${empty_screen/ ● ~\/work\/example/ ✱ Did you know}" "$(at 07:15:36)"
if [[ -z "$(sent)" && "$(cat "$tmp/err")" == "w9:p1: a no-response message is on screen but its layout was not recognized" ]]; then pass "an unrecognized layout around a no-response message is logged"; else fail "empty log" "got [$(sent)] err [$(cat "$tmp/err")]"; fi

reset_state
mkdir -p "$tmp/state/sent-w9_p10-1" "$tmp/state/sent-w9_p10-2" "$tmp/state/sent-w9_p10-3"
run "$(ev w9:p1 done devin)" "$limited" "$(at 07:15:36)"
if [[ "$(sent)" == "$one" ]]; then pass "a pane whose id extends this one does not count toward its cap"; else fail "prefix pane" "got [$(sent)] $(ls "$tmp/state")"; fi

reset_state
printf '%s\n' "$limited" > "$tmp/screen"
PATH="$tmp/bin:$PATH" HERDR_PLUGIN_EVENT_JSON="$(ev w9:p1 done devin)" HERDR_BIN_PATH="$tmp/bin/herdr" \
  FAKE_SCREEN="$tmp/screen" FAKE_SENT="$tmp/sent" FAKE_SLEPT="$tmp/slept" FAKE_CALLS="$tmp/calls" FAKE_NOW="$(at 07:15:36)" "$BASH" "$hook"
rc=$?
command -p sleep 0.5
if [[ -z "$(sent)" && -z "$(slept)" && "$rc" == 1 ]]; then pass "without a plugin state dir nothing is sent and it exits 1"; else fail "no state dir" "rc $rc got [$(sent)] [$(slept)]"; fi

exit "$fail"
