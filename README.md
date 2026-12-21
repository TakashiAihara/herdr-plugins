# herdr-plugins

[![test](https://github.com/TakashiAihara/herdr-plugins/actions/workflows/test.yml/badge.svg)](https://github.com/TakashiAihara/herdr-plugins/actions/workflows/test.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Plugins for [Herdr](https://herdr.dev), the terminal multiplexer for coding agents. Each directory is one self-contained plugin; install only the ones you need.

They come from running many Claude Code sessions side by side in Herdr: each plugin removes one manual step that would otherwise interrupt every session, and does it from Herdr's own hooks, actions and panes instead of a wrapper around `claude`.

## Plugins

| Plugin | What it does | Herdr | Platforms |
|---|---|---|---|
| [claude-dev-channels-accept](claude-dev-channels-accept/) | Answers Claude Code's development-channels warning so `claude --dangerously-load-development-channels` starts without a wrapper (`expect` and the like) | 0.9.3+ | Linux, macOS |
| [agent-sort](agent-sort/) | Switches the sort of Herdr's Agents view between presets from a config file, mixing your own pane tokens with Herdr's built-in fields, from a key or a popup (prebuilt binary, no runtime dependencies) | 0.9.5+ | Linux, macOS |
| [agent-launch](agent-launch/) | Pick a repo and type a task in a popup, and start an agent on it (one of several you configure) in a new workspace, in the directory of the pane you were in (prebuilt binary, no runtime dependencies) | 0.9.5+ | Linux, macOS |
| [session-resume](session-resume/) | A popup that searches your Claude Code sessions (titles, prompts, replies, tool calls), including ones that have stopped, and resumes one in a new workspace or jumps to the pane it already runs in (prebuilt binary, no runtime dependencies) | 0.9.5+ | Linux, macOS |
| [devin-rate-limit-retry](devin-rate-limit-retry/) | Resumes a Devin CLI session that stopped on the free-model rate limit (waits until the reset time it shows) or on a model that returned no response, and sends one message so it retries | 0.9.5+ | Linux, macOS |
| [agent-search](agent-search/) | A popup that jumps to an agent, searching every pane field and token, and sorting, grouping, prioritizing and reordering the list (prebuilt binary, no runtime dependencies) | 0.9.5+ | Linux, macOS |
| [workspace-notes](workspace-notes/) | One plain markdown note per workspace, edited in vim to the right of the agent: opens on its own when an agent starts, stays closed where you closed it, and an agent can read it by its workspace id | 0.9.5+ | Linux, macOS |
| [pane-respawn](pane-respawn/) | Replaces the focused Claude Code pane with a fresh one in the same place and resumes the same session there, for a pane whose screen stopped updating (prebuilt binary, no runtime dependencies) | 0.9.5+ | Linux, macOS |

Each plugin's README covers what it matches, when it acts, and where it deliberately leaves things to you.

## Install

```bash
herdr plugin install TakashiAihara/herdr-plugins/<plugin>
```

Pin a version with `--ref <tag-or-commit>`. Manage installed plugins with the usual Herdr commands:

```bash
herdr plugin list
herdr plugin update
herdr plugin uninstall <plugin-id>
herdr plugin log list --plugin <plugin-id>
```

## Design

- One problem per plugin. No shared runtime, no daemon, no dependency between plugins.
- Nothing to install besides the plugin. Hooks are plain `bash`; a plugin with an interactive UI, or one that has to read Herdr's JSON replies exactly, ships a prebuilt single binary (Rust, like Herdr itself) and builds from source only when no binary matches.
- Fail closed. When the screen or the event does not look exactly as expected, the plugin does nothing and leaves the pane as it would be without it. Failures exit non-zero so they show up in `herdr plugin log`.

## Layout

```text
<plugin>/
├── herdr-plugin.toml   # id, min_herdr_version, platforms, entrypoints
├── *.sh or src/        # the hook scripts, or the Rust crate of a plugin with a binary
├── README.md           # behavior and limits
└── tests/*_test.sh     # runs without Herdr
```

## Development

Try a working copy without publishing it:

```bash
herdr plugin link ./<plugin>
```

Run every plugin's tests, as CI does on Ubuntu and macOS (build the Rust plugins first):

```bash
cargo build --release --manifest-path agent-launch/Cargo.toml
cargo build --release --manifest-path agent-search/Cargo.toml
cargo build --release --manifest-path session-resume/Cargo.toml
cargo build --release --manifest-path agent-sort/Cargo.toml
cargo build --release --manifest-path pane-respawn/Cargo.toml
for t in */tests/*_test.sh; do bash "$t"; done
```

## License

[MIT](LICENSE)
