#!/usr/bin/env bash
# Herdr reports a pane whose Devin CLI stopped on the free-model rate limit, or on a
# model that returned no response, as done or idle. The retry is due only when that
# message is still the live block at the bottom of the screen: when later output sits
# below it, it is only a transcript of an old stop.
set -u

herdr="${HERDR_BIN_PATH:-herdr}"
state="${HERDR_PLUGIN_STATE_DIR:-}"
prompt='❭ Ask Devin to build features, fix bugs, or work on your code'
error_title='▲ Something went wrong'
empty_title='▲ Model returned no response'
send_text='Rate limit reset; continue where you left off. (sent by the herdr plugin devin-rate-limit-retry)'
empty_text='The model returned no response; continue where you left off. (sent by the herdr plugin devin-rate-limit-retry)'

read_pane() {
  "$herdr" pane read "$1" --source visible --lines 40 2>/dev/null
}

# Prints "HH MM" for the rate-limit message (its reset time) or "empty" for the
# no-response message, when that message is the live block right above an empty prompt.
stop_message() {
  local screen="$1" line body compact re title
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
  # A narrow pane cuts the placeholder short and ends it with "…"; a cut that still
  # starts with its first words means the prompt is empty (not text the user typed).
  local cut="${lines[i]%…}"
  [[ "${lines[i]}" == "$prompt" || ( "$cut" != "${lines[i]}" && "$cut" == "❭ Ask Devin to "* && "$prompt" == "$cut"* ) ]] || return 1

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
    if [[ "${lines[i]}" == "$error_title" || "${lines[i]}" == "$empty_title" ]]; then
      title="${lines[i]}"
      found=1
      break
    fi
    body="${lines[i]}$body"
  done
  (( found == 1 )) || return 1

  # A narrow pane folds the long message onto indented continuation lines; ignoring
  # whitespace keeps the fold itself from deciding whether this is the limit message.
  compact="${body//[[:space:]]/}"
  if [[ "$title" == "$empty_title" ]]; then
    # Same allowance as the limit message for text such as "(trace ID: ...)." in between.
    re='^Themodelendeditsturnwithoutaresponse\..*Sendamessagetocontinue\.$'
    [[ "$compact" =~ $re ]] || return 1
    echo empty
    return 0
  fi
  # Devin sometimes puts "(trace ID: ...)." between the reset time and the last sentence.
  re='^Reachedfreemodelratelimit\..*\(at([0-9]{2}):([0-9]{2})UTC\)\..*Sendamessagetoretry$'
  [[ "$compact" =~ $re ]] || return 1

  printf '%s %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}

if [[ "${1:-}" == --wait ]]; then
  (( $# == 4 )) || exit 1
  pane="$2"
  shown="$3"
  delay="$4"
  key="sent-${pane//[^A-Za-z0-9]/_}"

  [[ -n "$state" && -d "$state" ]] || exit 1
  id="$key-${shown/:/}"
  # A wait ended by a signal (a reboot or the server stopping) keeps its marker, so the
  # next event sees it overdue and re-arms; only a wait that ran to the end removes it.
  trap 'rm -f "$state/wait-$id" 2>/dev/null' EXIT
  trap 'trap - EXIT; exit 143' TERM HUP INT
  # Both drop this wait's marker before touching the claim: once the claim is free, a new
  # event can claim and arm again, and an exit trap running after that would remove the
  # new wait's marker instead.
  free_claim() { rm -f "$state/wait-$id"; trap - EXIT; rmdir "$state/$id"; }
  # Renamed by the time it was used, a no-response claim frees the name for the next stop
  # and still counts toward the hourly cap. The pid keeps the name unique if the clock
  # gives the same second twice.
  spend_claim() {
    rm -f "$state/wait-$id"; trap - EXIT
    mv "$state/$id" "$state/$key-e$(date -u +%s)-$$" ||
      echo "$pane: could not free the no-response claim; no further no-response retry in this pane until it is 24 h old"
  }

  sleep "$delay" || exit 1

  # Nothing was sent, so a read that failed gives the claim back for a later event.
  screen="$(read_pane "$pane")" || { echo "$pane: reading the screen failed, nothing sent"; free_claim; exit 1; }
  found="$(stop_message "$screen")"
  if [[ "$shown" == empty ]]; then
    # The no-response message carries no time to tell one stop from the next, so its
    # claim only holds while it is handled: once gone, a later stop gets its own retry.
    [[ "$found" == empty ]] || { echo "$pane: no-response message gone after the wait, nothing sent"; free_claim; exit 0; }
    text="$empty_text"
  else
    [[ -n "$found" ]] || { echo "$pane: limit message gone after the wait, nothing sent"; exit 0; }
    read -r hh mm <<< "$found"
    [[ "$hh:$mm" == "$shown" ]] || { echo "$pane: a different limit message after the wait, nothing sent"; exit 0; }
    text="$send_text"
  fi

  # On a real Devin pane, pane run left the text in the prompt without submitting it.
  # agent prompt submits text and Enter together and waits for Devin to start (or to
  # block on a dialog); --timeout only caps a herdr call that never returns.
  if out="$("$herdr" agent prompt "$pane" "$text" --wait --until working --until blocked --timeout 20000 2>&1)"; then
    if [[ "$shown" == empty ]]; then
      echo "$pane: sent the retry for the no-response message"
      spend_claim
    else
      echo "$pane: sent the retry for the reset at $shown UTC"
    fi
    exit 0
  fi
  re_code='"code":"([a-z_]+)"'
  code=unknown
  [[ "$out" =~ $re_code ]] && code="${BASH_REMATCH[1]}"
  case "$code" in
    # These are refused before any input is sent, so the claim goes back for a later
    # event to try again.
    agent_blocked|agent_not_found|server_not_running)
      echo "$pane: the retry was not sent ($code): $out"
      free_claim
      exit 1 ;;
    # Anything else (stalled, timeout, an unknown code or no JSON) may have come after
    # the text was typed: a wrong keep loses one retry, a wrong give-back sends twice.
    # The no-response claim has no time in its name, so keeping it would stop every later
    # no-response retry in the pane; it is spent instead, and the next event sends only
    # if the message is still the live block above an empty prompt.
    *)
      echo "$pane: the retry may have been sent but was not confirmed ($code); check the pane: $out"
      [[ "$shown" == empty ]] && spend_claim
      exit 1 ;;
  esac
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
if ! times="$(stop_message "$screen")"; then
  # The limit's last sentence near the bottom but no match means Devin changed the
  # wording or layout; say so in the plugin log instead of going quiet.
  tail_text="$(printf '%s\n' "$screen" | grep -v '^[[:space:]]*$' | tail -n 7)"
  [[ "$tail_text" == *"Send a message to retry"* && "$tail_text" == *"rate limit"* ]] &&
    echo "$pane: a rate limit message is on screen but its layout was not recognized" >&2
  [[ "$tail_text" == *"Send a message to continue"* && "$tail_text" == *"no response"* ]] &&
    echo "$pane: a no-response message is on screen but its layout was not recognized" >&2
  exit 0
fi
now=$(date -u +%s) || exit 0
if [[ "$times" == empty ]]; then
  # Nothing to wait for; the minute lets someone at the pane answer first.
  shown=empty
  delay=60
else
  read -r hh mm <<< "$times"
  shown="$hh:$mm"
  day_start=$((now - now % 86400))
  reset=$((day_start + 10#$hh * 3600 + 10#$mm * 60))
  ahead=$(( ((reset - now) % 86400 + 86400) % 86400 ))
  # The screen shows only HH:MM. A reset up to 6 h ahead is waited for; anything else is
  # read as already past (a message left on screen, often for hours), retried now. The
  # 60 s margin covers a reset that HH:MM shows rounded down to the minute.
  # shortcut: a limit longer than 6 h gets one early retry that fails, then the claim holds.
  if (( ahead <= 21600 )); then
    delay=$((ahead + 60))
  else
    delay=60
  fi
fi

[[ -n "$state" && -d "$state" ]] || { echo "HERDR_PLUGIN_STATE_DIR is not a directory" >&2; exit 1; }
find "$state" -maxdepth 1 -name 'sent-*' -mmin +1440 -exec rm -rf {} + 2>/dev/null

key="sent-${pane//[^A-Za-z0-9]/_}"
# The key ends in a sanitized pane id (no "-"), so "$key-*" cannot reach a pane whose
# id merely extends this one (w9_p1 vs w9_p10).
# Each message has its own cap, so a run of no-response stops does not use up the
# rate-limit retries (limit claims end in HHMM, no-response ones in "empty" or "e<time>").
pat="$key-[0-9]*"
[[ "$shown" == empty ]] && pat="$key-e*"
count=$(find "$state" -maxdepth 1 -name "$pat" -mmin -60 2>/dev/null | wc -l)
# A short reset can make each retry hit the next limit only minutes later; the cap
# stops that loop instead of letting the pane keep sending for as long as it repeats.
(( count >= 3 )) && exit 0

# The claim is named by the reset time as shown (HH:MM), not by the epoch computed from
# it, so the same message on screen keeps one claim however long it stays there.
id="$key-${shown/:/}"
# A wait killed with the machine or the Herdr server leaves its marker behind. The
# marker holds the time the wait ends; 2 minutes past it the wait is taken as dead and
# re-armed (a wait only stuck, say in a hung herdr call, still re-reads the screen).
ends="$(cat "$state/wait-$id" 2>/dev/null)"
if [[ "$ends" =~ ^[0-9]+$ ]] && (( now > ends + 120 )); then
  rm -f "$state/wait-$id"
  rmdir "$state/$id" 2>/dev/null
fi
# The reset time is part of the atomic claim: later events for the same message
# send nothing, while the next limit has a later reset and gets one retry of its own.
mkdir "$state/$id" 2>/dev/null || exit 0
if ! echo "$((now + delay))" > "$state/wait-$id"; then
  rmdir "$state/$id" 2>/dev/null
  exit 1
fi
# A session of its own keeps the wait alive if Herdr ends the hook's process group.
detach=(nohup)
command -v setsid >/dev/null 2>&1 && detach=(setsid nohup)
"${detach[@]}" "$BASH" "$0" --wait "$pane" "$shown" "$delay" </dev/null >>"$state/retry.log" 2>&1 &
exit 0
