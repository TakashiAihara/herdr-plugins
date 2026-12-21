#!/usr/bin/env bash
# Replaces the focused pane with a fresh pane in the same place and resumes the same
# Claude Code session there, for a pane whose screen stopped redrawing. Herdr sets
# HERDR_PANE_ID to the focused pane when it runs a plugin action.
set -u

herdr="${HERDR_BIN_PATH:-herdr}"
pane="${HERDR_PANE_ID:-}"

# Without a usable pane id there is no pane to respawn; Herdr sets HERDR_PANE_ID
# only for plugin actions on a focused pane.
if [[ -z "$pane" || ! "$pane" =~ ^[A-Za-z0-9_:-]+$ ]]; then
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
  # "resume" has to be an object key: inside a string value its quotes are escaped,
  # and no string value is followed by ':'.
  key_re='[{,][[:space:]]*"resume"[[:space:]]*:[[:space:]]*"((\\.|[^"\\])*)"'
  key_any_re='[{,][[:space:]]*"resume"[[:space:]]*:'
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
    if [[ $template != *'{id}'* ]]; then
      echo "pane-respawn: \"resume\" in $cfg has no {id} placeholder" >&2
      exit 1
    fi
    resume="$template"
  elif [[ $content =~ $key_any_re ]]; then
    echo "pane-respawn: \"resume\" in $cfg is not a string" >&2
    exit 1
  fi
fi

if ! reply="$("$herdr" pane get "$pane" 2>&1)"; then
  echo "pane-respawn: pane get $pane failed: $reply" >&2
  exit 1
fi

# Only a Claude Code session can be resumed; a pane without one, or with another
# agent's, is left alone.
sess_re='"agent_session"[[:space:]]*:[[:space:]]*\{([^}]*)\}'
if [[ ! $reply =~ $sess_re ]]; then
  echo "pane-respawn: pane $pane has no Claude Code session" >&2
  exit 1
fi
sess="${BASH_REMATCH[1]}"
agent_re='"agent"[[:space:]]*:[[:space:]]*"((\\.|[^"\\])*)"'
value_re='"value"[[:space:]]*:[[:space:]]*"((\\.|[^"\\])*)"'
agent=""
if [[ $sess =~ $agent_re ]]; then
  agent="${BASH_REMATCH[1]}"
fi
if [[ $agent != "claude" ]]; then
  echo "pane-respawn: pane $pane has no Claude Code session" >&2
  exit 1
fi
sid=""
if [[ $sess =~ $value_re ]]; then
  sid="${BASH_REMATCH[1]}"
fi
# The id is typed into a shell, so only the characters session ids use pass.
if [[ ! $sid =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "pane-respawn: could not read a session id for pane $pane" >&2
  exit 1
fi

# The new pane starts where claude runs, which is the foreground cwd when the pane
# has one; a backslash escape is refused rather than unescaped, since guessing it
# could put the new pane in the wrong directory.
dir=""
fg_re='"foreground_cwd"[[:space:]]*:[[:space:]]*"([^"]*)"'
cwd_re='"cwd"[[:space:]]*:[[:space:]]*"([^"]*)"'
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
if [[ -z "$new" ]]; then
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

# Closing the pane stops the process in it, so a failed close leaves the old claude
# running: the new pane is closed again and nothing is resumed, which could
# otherwise start the same session twice.
if ! out="$("$herdr" pane close "$pane" 2>&1)"; then
  echo "pane-respawn: could not close $pane: $out" >&2
  if ! undo="$("$herdr" pane close "$new" 2>&1)"; then
    echo "pane-respawn: could not close the new pane $new either: $undo" >&2
  fi
  exit 1
fi

cmd="${resume//\{id\}/$sid}"
if ! out="$("$herdr" pane run "$new" "$cmd" 2>&1)"; then
  echo "pane-respawn: could not run the resume command in $new; it is a plain shell in place of $pane: $out" >&2
  exit 1
fi
exit 0
