#!/usr/bin/env bash
# Herdr reports a pane whose Devin CLI hit the free-model rate limit as done or idle.
# The retry is due only when that message is still the live block at the bottom of
# the screen: when later output sits below it, it is only a transcript of an old stop.
set -u

herdr="${HERDR_BIN_PATH:-herdr}"
state="${HERDR_PLUGIN_STATE_DIR:-}"
prompt='❭ Ask Devin to build features, fix bugs, or work on your code'
error_title='▲ Something went wrong'
send_text='Rate limit reset; continue where you left off. (sent by the herdr plugin devin-rate-limit-retry)'

read_pane() {
  "$herdr" pane read "$1" --source visible --lines 40 2>/dev/null
}

rate_limit_time() {
  local screen="$1" line body compact re
  local lines=()
  local n i j steps found

  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -n "$line" ]] && lines+=("$line")
  done <<< "$screen"

  n=${#lines[@]}
  i=-1
  for ((j = n - 1; j >= 0; j--)); do
    if [[ "${lines[j]}" == "❭"* ]]; then
      i=$j
      break
    fi
  done
  (( i >= 0 )) || return 1
  [[ "${lines[i]}" == "$prompt" ]] || return 1

  j=$((i - 1))
  while (( j >= 0 )) && [[ "${lines[j]}" == "─"* ]]; do
    j=$((j - 1))
  done
  (( j >= 0 )) || return 1
  [[ "${lines[j]}" == "● "* ]] || return 1

  body=""
  found=0
  steps=0
  for ((i = j - 1; i >= 0 && steps < 10; i--)); do
    steps=$((steps + 1))
    if [[ "${lines[i]}" == "$error_title" ]]; then
      found=1
      break
    fi
    body="${lines[i]}$body"
  done
  (( found == 1 )) || return 1

  # A narrow pane folds the long message onto indented continuation lines; ignoring
  # whitespace keeps the fold itself from deciding whether this is the limit message.
  compact="${body//[[:space:]]/}"
  re='^Reachedfreemodelratelimit\..*\(at([0-9]{2}):([0-9]{2})UTC\)\.Sendamessagetoretry$'
  [[ "$compact" =~ $re ]] || return 1

  printf '%s %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}

if [[ "${1:-}" == --wait ]]; then
  (( $# == 5 )) || exit 1
  pane="$2"
  shown="$3"
  target="$4"
  delay="$5"
  key="sent-${pane//[^A-Za-z0-9]/_}"

  [[ -n "$state" && -d "$state" ]] || exit 1
  trap 'rm -f "$state/wait-$key-$target" 2>/dev/null' EXIT

  sleep "$delay" || exit 1

  screen="$(read_pane "$pane")" || exit 0
  times="$(rate_limit_time "$screen")" || exit 0
  read -r hh mm <<< "$times"
  [[ "$hh:$mm" == "$shown" ]] || exit 0

  # A failed send gives the claim back so a later event for the same message can
  # try again; the claim stays when the screen changed, since that is not a failure.
  "$herdr" pane run "$pane" "$send_text" || { rmdir "$state/$key-$target"; exit 1; }
  exit 0
fi

json="${HERDR_PLUGIN_EVENT_JSON:-}"

# The event's own fields lead the data object in this order (herdr 0.9.3). Matching
# them as one run keeps a same-named key inside a nested object such as state_labels
# from being read instead; any other shape is ignored.
re='"data":\{"type":"pane_agent_status_changed","pane_id":"([^"]+)","workspace_id":"[^"]*","agent_status":"([^"]+)","agent":"([^"]+)"'
[[ "$json" =~ $re ]] || exit 0
pane="${BASH_REMATCH[1]}"
[[ "${BASH_REMATCH[2]}" == "done" || "${BASH_REMATCH[2]}" == "idle" ]] || exit 0
[[ "${BASH_REMATCH[3]}" == "devin" ]] || exit 0

screen="$(read_pane "$pane")" || exit 0
times="$(rate_limit_time "$screen")" || exit 0
read -r hh mm <<< "$times"

now=$(date -u +%s) || exit 0
day_start=$((now - now % 86400))
target=$((day_start + 10#$hh * 3600 + 10#$mm * 60))
if (( target < now - 1800 )); then
  target=$((target + 86400))
fi
delay=$((target - now))
(( delay < 0 )) && delay=0
delay=$((delay + 5))

[[ -n "$state" && -d "$state" ]] || { echo "HERDR_PLUGIN_STATE_DIR is not a directory" >&2; exit 1; }
find "$state" -maxdepth 1 -name 'sent-*' -mmin +1440 -exec rm -rf {} + 2>/dev/null

key="sent-${pane//[^A-Za-z0-9]/_}"
# The key ends in a sanitized pane id (no "-"), so "$key-*" cannot reach a pane whose
# id merely extends this one (w9_p1 vs w9_p10).
count=$(find "$state" -maxdepth 1 -name "$key-*" -mmin -60 2>/dev/null | wc -l)
# A short reset can make each retry hit the next limit only minutes later; the cap
# stops that loop instead of letting the pane keep sending for as long as it repeats.
(( count >= 3 )) && exit 0

# The reset time is part of the atomic claim: later events for the same message
# send nothing, while the next limit has a later reset and gets one retry of its own.
mkdir "$state/$key-$target" 2>/dev/null || exit 0
if ! : > "$state/wait-$key-$target"; then
  rmdir "$state/$key-$target" 2>/dev/null
  exit 1
fi
nohup "$BASH" "$0" --wait "$pane" "$hh:$mm" "$target" "$delay" </dev/null >>"$state/retry.log" 2>&1 &
exit 0
