# pane-respawn

Replace the focused Claude Code pane with a fresh pane in exactly the same place and resume the same session in it, with one key. Meant for a pane whose screen stopped updating while the other panes keep working: the new pane starts from a clean terminal, and the conversation carries on where it was.

## Requirements

- Herdr 0.9.5+
- Linux or macOS, `bash`
- The pane must be one where Herdr detected Claude Code and its session id (the session shows in `herdr pane get <pane>` as `agent_session`)

## Install

```bash
herdr plugin install TakashiAihara/herdr-plugins/pane-respawn
```

Herdr does not let a plugin bind keys, so add one to your Herdr config:

```toml
[[keys.command]]
key = "prefix+shift+x"
type = "plugin_action"
command = "takashiaihara.pane-respawn.respawn"
description = "respawn this pane"
```

## What it does

On the focused pane:

1. Reads the Claude Code session id Herdr detected, and the directory Claude runs in.
2. Splits the pane and starts a shell in that directory in the new half.
3. Moves the focus onto the new pane.
4. Closes the old pane, which also stops the Claude Code process in it.
5. Types the resume command (`claude --resume <id>` by default) into the new pane.

Because the old pane is closed after the split, the new pane takes over the old pane's place and size; the rest of the layout does not move.

The old pane is closed before the session is resumed, so the same session never runs in two panes. If the old pane cannot be closed, the new pane is closed again and nothing is resumed.

## Configuration

`config.json` in the plugin's config directory (`herdr plugin config-dir takashiaihara.pane-respawn`):

```json
{
  "resume": "claude --resume {id} --model opus"
}
```

- `resume` is the command typed into the new pane; `{id}` is replaced by the session id and must be present. The default is `claude --resume {id}`.
- In the string, `\"` and `\\` are the only escapes accepted; any other escape stops the action before anything changes.

## Limits

- Only Claude Code panes. A pane without a detected Claude Code session (a plain shell, another agent) is left as it is.
- Whatever was on the old pane's screen and scrollback is gone; the conversation itself comes back through the resume.
- A zoomed pane has not been tried.

## When nothing happens

The reason is in the plugin log:

```bash
herdr plugin log list --plugin takashiaihara.pane-respawn
```
