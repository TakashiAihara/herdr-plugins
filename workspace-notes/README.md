# workspace-notes

One note per workspace, edited in vim in a split to the right of the agent. Use it for the route and the goal you keep in mind while an agent works, without typing them into the agent.

## Install

```bash
herdr plugin install TakashiAihara/herdr-plugins/workspace-notes
```

Requires Herdr 0.9.5 or later, `bash` and `vim`.

Bind the toggle to a key in Herdr's `config.toml` (`prefix+shift+m` is not one of Herdr's default keys):

```toml
[[keys.command]]
key = "prefix+shift+m"
type = "plugin_action"
command = "takashiaihara.workspace-notes.toggle"
description = "workspace-notes: open or close this workspace's note"
```

## What it does

- When Herdr detects an agent in a pane (`pane.agent_detected`), the workspace's note opens to the right of that pane, at 30% of its width, without taking focus.
- The toggle closes the note in the focused workspace, and that workspace stays closed: later agents in it do not open the note again. Toggling again opens it (focused) and clears that.
- So workspaces where you keep a note show it, and workspaces where you never want one stay clean, each on its own.
- Every change is written to the file at once (on leaving insert mode, after half a second without typing, and on each normal-mode change), so closing the pane in any way loses nothing. vim runs without a swap file, so the next open does not stop at a recovery prompt.
- At most one note pane per workspace: a second agent in the same workspace does not open another.

## Where the note is

```text
${XDG_DATA_HOME:-~/.local/share}/herdr/workspace-notes/<workspace id>.md
```

A plain markdown file named after the Herdr workspace id (`HERDR_WORKSPACE_ID`), so names with any characters (Japanese, spaces) never collide. `XDG_DATA_HOME` is the one the Herdr server runs with.

Nothing passes the note to the agent. An agent that wants to read it, for example to compare the result with your goal at the end of the session, can read it from its own pane:

```bash
cat "${XDG_DATA_HOME:-$HOME/.local/share}/herdr/workspace-notes/$HERDR_WORKSPACE_ID.md"
```

It is hidden only in the sense that nothing injects it; any process of your user can open the file.

## Limits

- A note belongs to a workspace id. Reopening a session in a new workspace (resuming it elsewhere) starts a new, empty note; the old file stays where it was.
- Only the toggle remembers "closed". Quitting vim with `:q` or closing the pane another way closes it until the next agent is detected in that workspace.
- Panes without an agent (a plain shell) do not open a note on their own; use the toggle.
- The 30% is of the pane the note opens next to, not of the whole tab.
- Two agents detected in the same workspace at the same moment can each open a note pane.

## Tests

```bash
bash workspace-notes/tests/notes_test.sh
```

Runs `notes.sh` and `edit.sh` against a fake `herdr` and a fake `vim`, without Herdr. The autosave in `notes.vim` is not covered by the tests.
