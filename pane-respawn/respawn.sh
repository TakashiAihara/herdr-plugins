#!/usr/bin/env bash
# Replaces the focused pane with a fresh pane in the same place and resumes the same
# Claude Code session there, for a pane whose screen stopped redrawing. Herdr sets
# HERDR_PANE_ID to the focused pane when it runs a plugin action.
set -u

herdr="${HERDR_BIN_PATH:-herdr}"
pane="${HERDR_PANE_ID:-}"

# The id is passed to herdr as an argument, so one starting with '-' would read as a flag.
if [[ ! "$pane" =~ ^[A-Za-z0-9_][A-Za-z0-9_:-]*$ ]]; then
  echo "pane-respawn: HERDR_PANE_ID is empty or not a pane id: '$pane'" >&2
  exit 1
fi

# The default resume command does not fit every setup, so config.json may name a
# different one; {id} marks where the session id goes.
resume='claude --resume {id}'
cfg=""
if [[ -n "${HERDR_PLUGIN_CONFIG_DIR:-}" ]]; then
  cfg="$HERDR_PLUGIN_CONFIG_DIR/config.json"
fi
if [[ -n "$cfg" && -f "$cfg" ]]; then
  if ! content="$(cat "$cfg" 2>/dev/null)"; then
    echo "pane-respawn: could not read $cfg" >&2
    exit 1
  fi
  # A regex, not a JSON parser (none is guaranteed on macOS). "resume" followed by ':'
  # can only be a key, and its string must end where the value ends, so an unescaped
  # quote inside it is refused rather than cut short.
  # shortcut: a "resume" key inside a nested object is read too; parse properly if the
  # config ever grows nested objects.
  key_re='"resume"[[:space:]]*:[[:space:]]*"((\\.|[^"\\])*)"[[:space:]]*[,}]'
  key_any_re='"resume"[[:space:]]*:'
  if [[ $content =~ $key_re ]]; then
    raw="${BASH_REMATCH[1]}"
    # Only \" and \\ are unescaped; any other escape is refused rather than guessed,
    # because the result is typed into a shell.
    template=""
    i=0
    while (( i < ${#raw} )); do
      ch="${raw:i:1}"
      if [[ $ch == '\' ]]; then
        case "${raw:$((i + 1)):1}" in
          '"' ) template+='"' ;;
          '\' ) template+='\' ;;
          * )
            printf '%s\n' "pane-respawn: \"resume\" in $cfg uses a backslash escape other than \\\" or \\\\" >&2
            exit 1
            ;;
        esac
        (( i += 2 ))
      else
        template+="$ch"
        (( i += 1 ))
      fi
    done
    if [[ $template == *[[:cntrl:]]* ]]; then
      echo "pane-respawn: \"resume\" in $cfg has a control character (a raw line break?)" >&2
      exit 1
    fi
    if [[ $template != *'{id}'* ]]; then
      echo "pane-respawn: \"resume\" in $cfg has no {id} placeholder" >&2
      exit 1
    fi
    resume="$template"
  elif [[ $content =~ $key_any_re ]]; then
    echo "pane-respawn: \"resume\" in $cfg is not a string, or the string is not closed where the value ends" >&2
    exit 1
  fi
fi

if ! reply="$("$herdr" pane get "$pane" 2>&1)"; then
  echo "pane-respawn: pane get $pane failed: $reply" >&2
  exit 1
fi

# Only a pane where Claude Code runs now can be respawned: the pane's own agent and its
# detected session must both be claude, so another agent's pane, or a session id Herdr
# reports in some other form than an id, is left alone.
pane_agent_re='^\{"id":"[^"]*","result":\{"pane":\{"agent":"claude",'
if [[ ! $reply =~ $pane_agent_re ]]; then
  echo "pane-respawn: pane $pane has no Claude Code session (no claude agent in: $reply)" >&2
  exit 1
fi
sess_re='"agent_session"[[:space:]]*:[[:space:]]*\{([^}]*)\}'
if [[ ! $reply =~ $sess_re ]]; then
  echo "pane-respawn: pane $pane has no Claude Code session" >&2
  exit 1
fi
sess="${BASH_REMATCH[1]}"
agent_re='"agent"[[:space:]]*:[[:space:]]*"((\\.|[^"\\])*)"'
kind_re='"kind"[[:space:]]*:[[:space:]]*"id"'
value_re='"value"[[:space:]]*:[[:space:]]*"((\\.|[^"\\])*)"'
agent=""
if [[ $sess =~ $agent_re ]]; then
  agent="${BASH_REMATCH[1]}"
fi
if [[ $agent != "claude" || ! $sess =~ $kind_re ]]; then
  echo "pane-respawn: pane $pane has no Claude Code session" >&2
  exit 1
fi
sid=""
if [[ $sess =~ $value_re ]]; then
  sid="${BASH_REMATCH[1]}"
fi
# The id is typed into a shell after --resume, so only the characters session ids use
# pass, and a leading '-' (which claude would read as a flag) does not.
if [[ ! $sid =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
  echo "pane-respawn: could not read a session id for pane $pane" >&2
  exit 1
fi

# The new pane starts in the directory of the pane's foreground process, which is claude
# while it runs, else in the pane's cwd; a backslash escape is refused rather than
# unescaped, since guessing it could put the new pane in the wrong directory. The first
# match is the pane's own field: Herdr 0.9.5 writes the pane's keys in sorted order, so
# both come before "tokens", the only object in the reply holding user values.
dir=""
fg_re='"foreground_cwd"[[:space:]]*:[[:space:]]*"([^"]+)"'
cwd_re='"cwd"[[:space:]]*:[[:space:]]*"([^"]+)"'
if [[ $reply =~ $fg_re ]]; then
  dir="${BASH_REMATCH[1]}"
elif [[ $reply =~ $cwd_re ]]; then
  dir="${BASH_REMATCH[1]}"
fi
if [[ -z "$dir" ]]; then
  echo "pane-respawn: pane $pane has no working directory: $reply" >&2
  exit 1
fi
if [[ $dir == *\\* ]]; then
  echo "pane-respawn: working directory of pane $pane has a backslash escape; refusing to guess: $dir" >&2
  exit 1
fi

if ! split_out="$("$herdr" pane split "$pane" --direction right --cwd "$dir" 2>&1)"; then
  echo "pane-respawn: could not split $pane: $split_out" >&2
  exit 1
fi
pane_id_re='"pane_id"[[:space:]]*:[[:space:]]*"([^"]+)"'
new=""
if [[ $split_out =~ $pane_id_re ]]; then
  new="${BASH_REMATCH[1]}"
fi
if [[ ! $new =~ ^[A-Za-z0-9_][A-Za-z0-9_:-]*$ || $new == "$pane" ]]; then
  echo "pane-respawn: split of $pane returned no pane id: $split_out" >&2
  exit 1
fi

# The focus moves onto the new pane before the old one closes: right after the
# split it is the old pane's right neighbour, and closing the focused pane first
# would send the focus somewhere else.
if ! focus_out="$("$herdr" pane focus --pane "$pane" --direction right 2>&1)"; then
  echo "pane-respawn: warning: could not move the focus onto $new: $focus_out" >&2
else
  landed=""
  foc_re='"focused_pane_id"[[:space:]]*:[[:space:]]*"([^"]*)"'
  if [[ $focus_out =~ $foc_re ]]; then
    landed="${BASH_REMATCH[1]}"
  fi
  if [[ $landed != "$new" ]]; then
    echo "pane-respawn: warning: the focus did not land on $new: $focus_out" >&2
  fi
fi

# Closing the pane stops the process in it. A failed close is checked against the pane
# itself: if it is still there, its claude may still run, so the focus goes back to it,
# the new pane is closed again and nothing is resumed (the same session would otherwise
# run twice); if it is gone, the respawn carries on.
if ! out="$("$herdr" pane close "$pane" 2>&1)"; then
  if ! still="$("$herdr" pane get "$pane" 2>&1)" && [[ $still == *'"code":"pane_not_found"'* ]]; then
    echo "pane-respawn: warning: closing $pane reported an error, but the pane is gone: $out" >&2
  else
    echo "pane-respawn: could not close $pane: $out" >&2
    "$herdr" pane focus --pane "$new" --direction left > /dev/null 2>&1 ||
      echo "pane-respawn: could not move the focus back to $pane" >&2
    if ! undo="$("$herdr" pane close "$new" 2>&1)"; then
      echo "pane-respawn: could not close the new pane $new either: $undo" >&2
    fi
    exit 1
  fi
fi

cmd="${resume//\{id\}/$sid}"
if ! out="$("$herdr" pane run "$new" "$cmd" 2>&1)"; then
  echo "pane-respawn: could not type the resume command into $new, a plain shell in place of $pane; run it there: $cmd ($out)" >&2
  exit 1
fi
exit 0
