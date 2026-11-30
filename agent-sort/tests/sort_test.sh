#!/usr/bin/env bash
# Runs agent-sort against a fake Herdr socket (a Unix socket server that records each request) and
# a fake herdr binary that records its argv. The popup is tested in Rust; everything it does goes
# through the subcommands tested here.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
bin="${AGENT_SORT_BIN:-$here/../target/release/agent-sort}"
tmp="$(mktemp -d)"
server_pid=
trap '[ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null; rm -rf "$tmp"' EXIT

command -v python3 > /dev/null || { echo "FAIL python3 is needed for the fake socket"; exit 1; }

cat > "$tmp/herdr" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_CALLS"
exit 0
FAKE
chmod +x "$tmp/herdr"

# Appends every request line to $FAKE_REQS and answers with the line in $FAKE_REPLY_FILE (or an
# agent_view result when that file is missing), echoing the request id.
cat > "$tmp/server.py" <<'PY'
import json, os, socket, sys
path, reqs, reply_file = sys.argv[1], sys.argv[2], sys.argv[3]
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind(path)
s.listen(16)
while True:
    c, _ = s.accept()
    f = c.makefile("rb")
    line = f.readline()
    with open(reqs, "ab") as out:
        out.write(line if line.endswith(b"\n") else line + b"\n")
    try:
        rid = json.loads(line).get("id")
    except Exception:
        rid = None
    if os.path.exists(reply_file):
        body = json.loads(open(reply_file).read())
    else:
        # Herdr's answer: a clear that owned the view leaves nothing active.
        cleared = rid is not None and b"agent.view.clear" in line
        body = {"result": {"type": "agent_view", "active": not cleared}}
    body["id"] = rid
    c.sendall((json.dumps(body) + "\n").encode())
    c.close()
PY
python3 "$tmp/server.py" "$tmp/sock" "$tmp/reqs" "$tmp/reply.json" &
server_pid=$!
for _ in $(seq 50); do [ -S "$tmp/sock" ] && break; sleep 0.1; done
[ -S "$tmp/sock" ] || { echo "FAIL the fake socket did not start"; exit 1; }

export EDITOR=false VISUAL=
export HERDR_SOCKET_PATH="$tmp/sock" HERDR_BIN_PATH="$tmp/herdr" HERDR_PLUGIN_ID=test.agent-sort
export HERDR_PLUGIN_CONFIG_DIR="$tmp/config" HERDR_PLUGIN_STATE_DIR="$tmp/state" FAKE_CALLS="$tmp/calls" FAKE_REQS="$tmp/reqs"
mkdir -p "$HERDR_PLUGIN_CONFIG_DIR" "$HERDR_PLUGIN_STATE_DIR"
cfg="$HERDR_PLUGIN_CONFIG_DIR/config.toml"
state="$HERDR_PLUGIN_STATE_DIR/state.json"

fails=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want: $3"; echo "  got:  $2"; fails=$((fails + 1)); fi
}
# Fresh calls and requests for the next step; config and state stay unless a step resets them.
fresh() { : > "$tmp/calls"; : > "$tmp/reqs"; rm -f "$tmp/reply.json"; }
reset() { fresh; rm -f "$cfg" "$state"; }
run() { "$bin" "$@" > "$tmp/out" 2> "$tmp/err"; }
# One line per request: method, then params with keys sorted, so the comparison ignores key order.
reqs() {
  python3 -c '
import json, sys
for line in open(sys.argv[1]):
    if line.strip():
        try:
            r = json.loads(line)
            print(r["method"], json.dumps(r["params"], sort_keys=True, separators=(",", ":")))
        except Exception:
            print("UNPARSABLE", line.strip())
' "$tmp/reqs"
}
preset_in_state() { python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1])).get("preset", "missing")))' "$state" 2>/dev/null || echo "no state"; }

ATTENTION='"sort":[{"field":"attention","order":"desc"},{"field":"state_change_seq","order":"desc"}]'
RECENT='"sort":[{"field":"state_change_seq","order":"desc"}]'
SPACES='"sort":[{"field":"workspace_order","order":"asc"}]'

SRC='"source":"plugin:test.agent-sort"'

reset
run probe
check "probe answers ok without touching Herdr" "$(cat "$tmp/out"; reqs; cat "$tmp/calls")" "ok"

reset
run presets
check "without a config Herdr's sorts are listed, then the built-in preset" "$(cat "$tmp/out")" "spaces
priority
recent"

reset
run next; rc=$?
check "next without state applies Herdr's spaces, the first in the list, and saves it" \
  "$(echo "rc=$rc"; reqs; preset_in_state)" \
  "rc=0
agent.view.set {\"label\":\"spaces\",$SPACES,$SRC}
\"spaces\""
check "next tells the user which preset is active" "$(grep -c 'notification show.*spaces' "$tmp/calls")" "1"

fresh; run next
check "next moves on to Herdr's priority" "$(reqs; preset_in_state)" "agent.view.set {\"label\":\"priority\",$ATTENTION,$SRC}
\"priority\""
fresh; run next
check "next moves from Herdr's sorts to the first preset" "$(reqs; preset_in_state)" "agent.view.set {\"label\":\"recent\",$RECENT,$SRC}
\"recent\""
fresh; run next
check "next wraps around after the last preset to Herdr's spaces" "$(reqs; preset_in_state)" "agent.view.set {\"label\":\"spaces\",$SPACES,$SRC}
\"spaces\""
fresh; run restore
check "restore re-applies a saved Herdr sort like any preset" "$(reqs)" "agent.view.set {\"label\":\"spaces\",$SPACES,$SRC}"

fresh; echo '{"preset":"attention"}' > "$state"; run restore; rc=$?
check "a saved attention, no longer a built-in, is reported gone once like any removed preset" \
  "$(echo "rc=$rc"; reqs; grep -c 'notification show.*attention.*no longer in the config' "$tmp/calls"; [ -e "$state" ] && echo "state kept" || echo "state removed")" "rc=0
1
state removed"
fresh; run set attention; rc=$?
check "set attention applies priority" "$(echo "rc=$rc"; reqs; preset_in_state)" "rc=0
agent.view.set {\"label\":\"priority\",$ATTENTION,$SRC}
\"priority\""
fresh; rm -f "$state"; echo 'default = "attention"' > "$cfg"; run restore; rc=$?
check "a config that only sets default = attention still loads and means priority" "$(echo "rc=$rc"; reqs)" "rc=0
agent.view.set {\"label\":\"priority\",$ATTENTION,$SRC}"
rm -f "$cfg"

fresh; run set workspace; rc=$?
check "set workspace, an old built-in name, applies spaces" "$(echo "rc=$rc"; reqs; preset_in_state)" "rc=0
agent.view.set {\"label\":\"spaces\",$SPACES,$SRC}
\"spaces\""
fresh; run set recent; rc=$?
check "set applies the named preset" "$(echo "rc=$rc"; reqs; preset_in_state)" "rc=0
agent.view.set {\"label\":\"recent\",$RECENT,$SRC}
\"recent\""

fresh; run set nope; rc=$?
check "set with an unknown name fails, names it, sends nothing and keeps the state" \
  "$(echo "rc=$rc"; reqs; preset_in_state; grep -c nope "$tmp/err")" "rc=1
\"recent\"
1"

fresh; run clear; rc=$?
check "clear removes the plugin's view and remembers that nothing is applied" \
  "$(echo "rc=$rc"; reqs; preset_in_state; grep -c 'notification show.*cleared' "$tmp/calls")" "rc=0
agent.view.clear {$SRC}
null
1"

fresh; run restore; rc=$?
check "restore after clear sends nothing" "$(echo "rc=$rc"; reqs)" "rc=0"

fresh; echo '{"preset":"recent"}' > "$state"
echo '{"result":{"type":"agent_view","active":true,"source":"plugin:other.thing"}}' > "$tmp/reply.json"
run clear; rc=$?
check "clear while another source owns the view says so instead of cleared, and drops our preset" \
  "$(echo "rc=$rc"; preset_in_state; grep -c 'notification show.*set by plugin:other.thing' "$tmp/calls"; grep -c 'notification show.*cleared' "$tmp/calls")" "rc=0
null
1
0"
fresh; echo '{"preset":null}' > "$state"

fresh; run next
check "next after clear starts again from the first in the list" "$(reqs; preset_in_state)" "agent.view.set {\"label\":\"spaces\",$SPACES,$SRC}
\"spaces\""

fresh; run set recent; fresh; run restore; rc=$?
check "restore applies the saved preset" "$(echo "rc=$rc"; reqs)" "rc=0
agent.view.set {\"label\":\"recent\",$RECENT,$SRC}"
check "restore does not notify on success" "$(grep -c 'notification show' "$tmp/calls")" "0"

reset; run restore; rc=$?
check "restore with no state and no default sends nothing" "$(echo "rc=$rc"; reqs)" "rc=0"

reset
cat > "$cfg" <<'TOML'
default = "prio"

[[sort_presets]]
name = "prio"
sort = [
  { token = "prio", order = "desc" },
  { field = "attention", order = "desc" },
  { field = "state_change_seq" },
]
filter = { op = "in", field = "status", values = ["blocked", "done", "working"] }

[[sort_presets]]
name = "repo"
sort = [{ token = "repo" }]
TOML
run presets
check "a config replaces the built-in presets and keeps Herdr's sorts first" "$(cat "$tmp/out")" "spaces
priority
prio
repo"
run restore; rc=$?
check "restore with no state applies the config default, mixing tokens and fields, order defaulting to asc, filter passed through" \
  "$(echo "rc=$rc"; reqs)" \
  "rc=0
agent.view.set {\"filter\":{\"field\":\"status\",\"op\":\"in\",\"values\":[\"blocked\",\"done\",\"working\"]},\"label\":\"prio\",\"sort\":[{\"field\":{\"token\":\"prio\"},\"order\":\"desc\"},{\"field\":\"attention\",\"order\":\"desc\"},{\"field\":\"state_change_seq\",\"order\":\"asc\"}],$SRC}"
fresh; run next
check "next without state starts from the config default" "$(reqs)" "agent.view.set {\"label\":\"repo\",\"sort\":[{\"field\":{\"token\":\"repo\"},\"order\":\"asc\"}],$SRC}"

fresh; echo '{"preset":"gone"}' > "$state"; run restore; rc=$?
check "restore of a saved preset the config no longer has says so once, forgets it and applies the default" \
  "$(echo "rc=$rc"; reqs | grep -o '"label":"[a-z]*"'; grep -c 'notification show.*error.*gone' "$tmp/calls"; preset_in_state)" "rc=0
\"label\":\"prio\"
1
no state"
check "restore removed the state file itself" "$([ -e "$state" ] && echo present || echo absent)" "absent"
fresh; run restore
check "the next startup applies the default without another notification" \
  "$(reqs | grep -o '"label":"[a-z]*"'; grep -c 'notification show' "$tmp/calls")" "\"label\":\"prio\"
0"

fresh; echo '{"preset":"gone"}' > "$state"; run next
check "next from a preset the config no longer has continues from the default" "$(reqs | grep -o '"label":"[a-z]*"'; preset_in_state)" "\"label\":\"repo\"
\"repo\""

reset; echo 'sort_presets = []' > "$cfg"
run presets; rc=$?
check "an empty sort_presets list leaves only Herdr's sorts" "$(echo "rc=$rc"; cat "$tmp/out")" "rc=0
spaces
priority"
fresh; run next; rc1=$?; run next; rc2=$?; run next; rc3=$?
check "next cycles through Herdr's two sorts alone and wraps to spaces" "$(echo "rc=$rc1 $rc2 $rc3"; reqs; preset_in_state)" "rc=0 0 0
agent.view.set {\"label\":\"spaces\",$SPACES,$SRC}
agent.view.set {\"label\":\"priority\",$ATTENTION,$SRC}
agent.view.set {\"label\":\"spaces\",$SPACES,$SRC}
\"spaces\""

bad() { # bad <description> <config> <text the error must contain>
  reset; echo '{"preset":"x"}' > "$state"; printf '%s\n' "$2" > "$cfg"
  for cmd in next restore "set x"; do
    fresh
    # shellcheck disable=SC2086
    run $cmd; rc=$?
    check "$1 ($cmd)" \
      "$(echo "rc=$rc"; reqs; preset_in_state; grep -c -- "$3" "$tmp/err"; grep -c 'notification show' "$tmp/calls")" \
      "rc=1
\"x\"
1
1"
  done
}
bad "an unknown field is a config error" '[[sort_presets]]
name = "x"
sort = [{ field = "nope" }]' 'nope'
bad "an empty sort is a config error" '[[sort_presets]]
name = "x"
sort = []' 'sort'
bad "duplicate preset names are a config error" '[[sort_presets]]
name = "x"
sort = [{ field = "agent" }]
[[sort_presets]]
name = "x"
sort = [{ field = "seen" }]' 'duplicate'
bad "a preset named like one of Herdr's sorts is a config error" '[[sort_presets]]
name = "priority"
sort = [{ field = "agent" }]' 'preset name "priority" is taken by Herdr'
bad "a default that names no preset is a config error" 'default = "y"
[[sort_presets]]
name = "x"
sort = [{ field = "agent" }]' '"y"'
bad "an invalid token name is a config error" '[[sort_presets]]
name = "x"
sort = [{ token = "a b" }]' 'a b'
bad "an order other than asc or desc is a config error" '[[sort_presets]]
name = "x"
sort = [{ field = "agent", order = "down" }]' 'down'
bad "an entry with both token and field is a config error" '[[sort_presets]]
name = "x"
sort = [{ field = "agent", token = "prio" }]' 'token'
bad "a file that is not TOML is a config error" 'this is = = not toml' 'config.toml'
bad "a preset name with a newline is a config error" '[[sort_presets]]
name = "x\ny"
sort = [{ field = "agent" }]' 'control character'
bad "sort_presets written below [keys] is a config error outside the popup too" '[keys]
up = "k"
sort_presets = []' 'sort_presets is set inside keys, so TOML reads it as a key of the keys table; take it out of keys and write it as a top-level line, above every \[table\] header'
run presets; rc=$?
check "and presets reports the [keys] form instead of listing recent" "$(echo "rc=$rc"; cat "$tmp/out"; grep -c 'sort_presets is set inside keys, so TOML reads it as a key of the keys table; take it out of keys and write it as a top-level line, above every \[table\] header' "$tmp/err")" "rc=1
1"
bad "sort_presets written below [[keys]] is a config error outside the popup too" '[[keys]]
up = "k"
sort_presets = []' 'sort_presets is set inside keys, so TOML reads it as a key of the keys table; take it out of keys and write it as a top-level line, above every \[table\] header'
run presets; rc=$?
check "and presets reports the [[keys]] form instead of listing recent" "$(echo "rc=$rc"; cat "$tmp/out"; grep -c 'sort_presets is set inside keys, so TOML reads it as a key of the keys table; take it out of keys and write it as a top-level line, above every \[table\] header' "$tmp/err")" "rc=1
1"
bad "sort_presets written below [[keys.command]] is a config error outside the popup too" '[[keys.command]]
key = "prefix+s"
sort_presets = []' 'sort_presets is set inside keys, so TOML reads it as a key of the keys table; take it out of keys and write it as a top-level line, above every \[table\] header'
run presets; rc=$?
check "and presets reports the [[keys.command]] form instead of listing recent" "$(echo "rc=$rc"; cat "$tmp/out"; grep -c 'sort_presets is set inside keys, so TOML reads it as a key of the keys table; take it out of keys and write it as a top-level line, above every \[table\] header' "$tmp/err")" "rc=1
1"

reset; mkdir "$cfg"
run presets; rc=$?
check "a config that exists but cannot be read is an error, not the built-ins" "$(echo "rc=$rc"; cat "$tmp/out"; grep -c 'config.toml' "$tmp/err")" "rc=1
1"
rmdir "$cfg"

reset
printf '[[sort_presets]]\nname = "x"\nsort = [{ field = "agent" }]\n[keys]\nedit = "ctrl-nonsense"\n' > "$cfg"
echo '{"preset":"x"}' > "$state"
run restore
check "restore ignores keys it does not use, even unusable ones" "$(reqs)" "agent.view.set {\"label\":\"x\",\"sort\":[{\"field\":\"agent\",\"order\":\"asc\"}],$SRC}"
fresh; run set x; rc=$?
check "set ignores unusable keys too" "$(echo "rc=$rc"; reqs)" "rc=0
agent.view.set {\"label\":\"x\",\"sort\":[{\"field\":\"agent\",\"order\":\"asc\"}],$SRC}"

reset
echo '{"preset":"recent"}' > "$state"
echo '{"error":{"code":"invalid_params","message":"boom from herdr"}}' > "$tmp/reply.json"
run next; rc=$?
check "an error from Herdr fails, shows its message and keeps the state" \
  "$(echo "rc=$rc"; preset_in_state; grep -c 'boom from herdr' "$tmp/err"; grep -c 'notification show' "$tmp/calls")" "rc=1
\"recent\"
1
1"

reset
HERDR_SOCKET_PATH="$tmp/no-such-sock" run next; rc=$?
check "an unreachable socket fails and saves nothing" "$(echo "rc=$rc"; preset_in_state)" "rc=1
no state"

reset
run open; rc=$?
check "open opens the picker popup" "$(echo "rc=$rc"; cat "$tmp/calls")" "rc=0
plugin pane open --plugin test.agent-sort --entrypoint picker"

reset
EDITOR=true VISUAL= run edit; rc=$?
check "edit writes a commented template when there is no config" \
  "$(echo "rc=$rc"; [ -s "$cfg" ] && echo written; grep -q '^#' "$cfg" && echo commented)" "rc=0
written
commented"
run presets
check "the template holds the built-in preset" "$(cat "$tmp/out")" "spaces
priority
recent"
echo '# my own line' >> "$cfg"
cp "$cfg" "$tmp/template"
fresh; EDITOR=true VISUAL= run edit
check "edit leaves an existing config alone" "$(cmp -s "$cfg" "$tmp/template" && echo same)" "same"


reset
echo '{"preset":"mine"}' > "$state"
cat > "$tmp/editor" <<'SH'
#!/bin/sh
printf '[[sort_presets]]\nname = "mine"\nsort = [{ token = "prio", order = "desc" }]\n' > "$1"
SH
chmod +x "$tmp/editor"
VISUAL="$tmp/editor" EDITOR=false run edit; rc=$?
check "edit runs \$VISUAL over \$EDITOR, then reapplies the active preset from the new config" "$(echo "rc=$rc"; reqs)" "rc=0
agent.view.set {\"label\":\"mine\",\"sort\":[{\"field\":{\"token\":\"prio\"},\"order\":\"desc\"}],$SRC}"

fresh
cat > "$tmp/editor" <<'SH'
#!/bin/sh
printf '[[sort_presets]]\nname = "other"\nsort = [{ field = "agent" }]\n' > "$1"
SH
VISUAL="$tmp/editor" EDITOR=false run edit; rc=$?
check "edit that drops the active preset with no default takes our view down and says so" \
  "$(echo "rc=$rc"; reqs; grep -c 'notification show.*mine.*gone' "$tmp/calls"; [ -e "$state" ] && echo "state kept" || echo "state removed")" "rc=0
agent.view.clear {$SRC}
1
state removed"

fresh; mkdir -p "$tmp/bin"; printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/vi"; chmod +x "$tmp/bin/vi"
VISUAL='   ' EDITOR= PATH="$tmp/bin:$PATH" run edit; rc=$?
check "a blank \$VISUAL falls back to vi instead of running the config" "$(echo "rc=$rc")" "rc=0"

fresh
VISUAL=false run edit; rc=$?
check "an editor that fails is an error and applies nothing" "$(echo "rc=$rc"; reqs; grep -c 'editor' "$tmp/err")" "rc=1
1"

fresh; echo '{"preset":"mine"}' > "$state"
cat > "$tmp/editor" <<'SH'
#!/bin/sh
printf 'default = "other"\n[[sort_presets]]\nname = "first"\nsort = [{ field = "seen" }]\n[[sort_presets]]\nname = "other"\nsort = [{ field = "agent" }]\n' > "$1"
SH
VISUAL="$tmp/editor" EDITOR=false run edit; rc=$?
check "edit that drops the active preset applies the default, says both, and forgets the name" \
  "$(echo "rc=$rc"; reqs | grep -o '"label":"[a-z]*"'; grep -c 'notification show.*mine.*gone.*other' "$tmp/calls"; preset_in_state)" "rc=0
\"label\":\"other\"
1
no state"
fresh; run restore; rc=$?
check "and the next startup applies the default without reporting the drop again" \
  "$(echo "rc=$rc"; reqs | grep -o '"label":"[a-z]*"'; grep -c 'notification show' "$tmp/calls")" "rc=0
\"label\":\"other\"
0"

fresh
printf '#!/bin/sh\necho "broken = = =" > "$1"\n' > "$tmp/editor"
VISUAL="$tmp/editor" EDITOR=false run edit; rc=$?
check "edit that leaves a broken config fails without applying" "$(echo "rc=$rc"; reqs; grep -c 'config.toml' "$tmp/err")" "rc=1
1"

[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
