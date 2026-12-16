#!/usr/bin/env bash
# Runs inside the note pane. notes.vim writes every change, so closing the pane (the
# toggle, or Herdr's own close) loses nothing; -n keeps vim from leaving a swap file
# that would stop the next open with a recovery prompt. vim creates the note, so the
# umask is set here: otherwise the Herdr server's applies.
umask 077
exec vim -n -S "${HERDR_PLUGIN_ROOT:-$(dirname "$0")}/notes.vim" -- "${WORKSPACE_NOTE:?}"
