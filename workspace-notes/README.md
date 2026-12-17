# workspace-notes

One note per workspace, edited in vim in a split to the right of the agent. Use it for the route and the goal you keep in mind while an agent works, without typing them into the agent.

## Install

```bash
herdr plugin install TakashiAihara/herdr-plugins/workspace-notes
```

Requires Herdr 0.9.5 or later, `bash` and `vim`.

Bind the two actions to keys in Herdr's `config.toml` (neither `prefix+shift+m` nor `prefix+shift+e` is one of Herdr's default keys):

```toml
[[keys.command]]
key = "prefix+shift+m"
type = "plugin_action"
command = "takashiaihara.workspace-notes.toggle"
description = "workspace-notes: open or close this workspace's note"

[[keys.command]]
key = "prefix+shift+e"
type = "plugin_action"
command = "takashiaihara.workspace-notes.focus"
description = "workspace-notes: jump into this workspace's note, or back from it"
```

## What it does

- When Herdr detects an agent in a pane (`pane.agent_detected`), the workspace's note opens to the right of that pane, at 30% of its width, without taking focus.
- The toggle closes the note in the focused workspace, and that workspace stays closed: later agents in it do not open the note again. Toggling again opens it (focused) and clears that.
- So workspaces where you keep a note show it, and workspaces where you never want one stay clean, each on its own.
- The focus action moves the focus into the note from any other pane of the workspace (switching to its tab if needed), and from the note back to the pane it was opened next to: by id when that pane runs an agent, otherwise to the pane on the note's left. With the note closed it opens it, focused. Pressed in a note pane that came back as a plain shell after a Herdr restart, it leaves that shell and opens a live note next to it.
- Every change is written to the file as you type, in insert mode and the completion menu too, so closing the pane in any way loses nothing; `:w`, `:wq` and `:x` work as usual. Each write goes to a temp file renamed over the note, so a failed write (a full disk) leaves the previous note whole and shows an error in the pane. The pane owns the note: if another program rewrote the file, the pane does not reload it, and the next keystroke writes the pane's text over it, with no prompt in the way. vim runs without a swap file, so the next open does not stop at a recovery prompt.
- The file is written as UTF-8 with LF line ends, whatever `fileencoding` / `fileformat` your vimrc sets.
- At most one note pane per workspace: a second agent in the same workspace, or two events at once, do not open another. After a Herdr restart the next agent opens one live note again; a note pane that came back as a plain shell is closed first.
- The file is created on the first write, so workspaces where you never write anything leave no file. The directory and files are readable by your user only.

## Where the note is

```text
${XDG_DATA_HOME:-~/.local/share}/herdr/workspace-notes/<workspace id>.md
```

A plain markdown file named after the Herdr workspace id (`HERDR_WORKSPACE_ID`), not the workspace name, so two workspaces whose names are both Japanese or contain spaces still get separate notes. `XDG_DATA_HOME` is the one the Herdr server runs with; if you set it, set it the same way for the shells your agents run in, or read the path with the server's value.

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
- One note per workspace, not per tab: an agent in a second tab of the same workspace gets no note of its own, and the toggle there closes the note shown in the first tab.
- Closing the agent pane leaves the note pane alone, at full width.
- A toggle pressed while the plugin is still opening the note for a new agent (about a second) is ignored; press it again.
- vim starts in the plugin's directory, so relative paths in `:e` resolve there.
- Requires `vim` on the Herdr server's `PATH`; without it nothing opens and the reason is in `herdr plugin log list --plugin takashiaihara.workspace-notes`.

## Tests

```bash
bash workspace-notes/tests/notes_test.sh
```

Runs `notes.sh` and `edit.sh` against a fake `herdr` and a fake `vim`, without Herdr, and `notes.vim` in a real `vim` under `script` (a pty): text typed in insert mode must be on disk when vim is quit without saving. These checks are skipped when `vim`, `script` or `timeout` is missing (stock macOS has no `timeout`).
