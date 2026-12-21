# pane-respawn

Replace the focused Claude Code pane with a fresh pane in exactly the same place and resume the same session in it, with one key. Meant for a pane whose screen stopped updating while the other panes keep working: the new pane starts from a clean terminal, and the conversation carries on where it was.

## Requirements

- Herdr 0.9.5+
- Linux or macOS (x86_64 or arm64). Installing downloads a prebuilt binary; nothing else is needed at runtime. On another CPU architecture, or when the download fails, it builds from source and needs a Rust toolchain.
- The pane must be one where Herdr shows Claude Code as the pane's agent and has detected its session id (in `herdr pane get <pane>`, `"agent":"claude"` and an `agent_session` of kind `id`)

## Install

```bash
herdr plugin install TakashiAihara/herdr-plugins/pane-respawn
```

Herdr does not let a plugin bind keys, so add one to your Herdr config:

```toml
[[keys.command]]
key = "prefix+shift+o"
type = "plugin_action"
command = "takashiaihara.pane-respawn.respawn"
description = "respawn this pane"
```

## What it does

On the focused pane:

1. Reads the Claude Code session id Herdr detected, and the directory of the pane's foreground process (Claude while it runs), or the pane's directory when there is none.
2. Splits the pane and starts a shell in that directory in the new half.
3. Moves the focus onto the new pane.
4. Closes the old pane, which also stops the Claude Code process in it.
5. Types the resume command (`claude --resume <id>` by default) into the new pane.

Because the old pane is closed after the split, the new pane takes over the old pane's place and size; the rest of the layout does not move.

The old pane is closed before the session is resumed, so one press never leaves the session running in two panes. If closing the old pane fails and the pane is still there, the focus goes back to it, the new pane is closed again, and nothing is resumed. If typing the resume command fails, the log has the command to type into the new pane yourself.

## Configuration

`config.json` in the plugin's config directory (`herdr plugin config-dir takashiaihara.pane-respawn`):

```json
{
  "resume": "claude --resume {id} --model opus"
}
```

- `resume` is the command typed into the new pane; `{id}` is replaced by the session id and must be present. The default is `claude --resume {id}`.
- Only the top-level `resume` is read. A file that is not valid JSON (a raw line break inside a string included), a `resume` that is not a string, or one that contains a control character (an escaped `\n` or `\t`) stops the action before anything changes.

## Limits

- Only Claude Code panes. A pane without a detected Claude Code session (a plain shell, another agent) is left as it is.
- Whatever was on the old pane's screen and scrollback is gone; the conversation itself comes back through the resume.
- Pressing the key again while a respawn is still running starts a second one on the same pane, which can resume the session in two panes. Press it once.
- The key acts at once, without asking. A turn Claude is working on is cut off, and tools it was running stop with it.
- The new pane runs only the `resume` command in a fresh shell: flags and environment variables the old Claude was started with (`--model`, `--dangerously-skip-permissions`, `CLAUDE_CONFIG_DIR`, a wrapper script) are not carried over. Put what you always need into `resume`.
- The new pane has a new pane id, so anything keyed by the old id does not follow it: pane tokens are gone (a sort or search that uses them sees the new pane without them until whatever reported them reports again), other plugins' records point at the old id, and Herdr may list the agent in a different place.
- If Claude had a foreground child running in another directory (an editor it opened), the new pane starts there and the resume may not find the session.
- A zoomed pane has not been tried.

## When nothing happens

The reason is in the plugin log:

```bash
herdr plugin log list --plugin takashiaihara.pane-respawn
```
