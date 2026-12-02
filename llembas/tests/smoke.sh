#!/usr/bin/env bash
# Smoke test of built binaries, with no display: the identity (names, directories, variables),
# the built-in LLeMbas layer, and the `cli` commands the LLeMbas CLI drives a pane with.
#
#   llembas/tests/smoke.sh <dir with llembas-tty, llembas-tty-mux-server>
#
# Starts a headless mux server in a scratch HOME, talks to it, and stops it. Nothing of the
# person's own is read or written. CI runs it on what it has just built.
set -uo pipefail
BIN="$(cd "${1:?usage: smoke.sh <dir with the binaries>}" && pwd)"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TTY="${SMOKE_TTY:-$BIN/llembas-tty}"
MUX="${SMOKE_MUX:-$BIN/llembas-tty-mux-server}"
# The names under test; SMOKE_PREFIX=WEZTERM runs the same steps against upstream's binaries.
P="${SMOKE_PREFIX:-LLEMBAS_TTY}"
APPDIR="${SMOKE_APPDIR:-llembas-tty}"

work="$(mktemp -d)"
pid=""
failed=0
# shellcheck disable=SC2317  # reached through the trap
cleanup() {
  if [ -n "$pid" ]; then kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; fi
  rm -rf "${work:?}"
}
trap cleanup EXIT
mkdir -p "$work/home" "$work/run" "$work/cfg"
chmod 700 "$work/run"

clean() { env -i PATH=/usr/bin:/bin HOME="$work/home" XDG_RUNTIME_DIR="$work/run" XDG_CONFIG_HOME="$work/cfg" "$@"; }
ok() { echo "ok   $1"; }
# On GitHub a failure is also an annotation on the run: a line, with newlines made visible.
note() { [ -z "${GITHUB_ACTIONS:-}" ] || printf '::error title=smoke::%s\n' "$(printf '%s' "$1" | head -c 900 | tr '\n\r' '  ' | sed 's/%/%25/g')"; }
bad() { echo "FAIL $1"; note "$1"; failed=1; }
expect() { # name, text, pattern
  if printf '%s' "$2" | grep -Eq -- "$3"; then ok "$1"; else bad "$1: wanted /$3/ in: $2"; fi
}

version="$(tr -d '[:space:]' < "$ROOT/VERSION")"
if [ "$P" = LLEMBAS_TTY ]; then
  expect "--version names us and our version" "$(clean "$TTY" --version)" "^llembas-tty ${version//./\\.} \(based on WezTerm .+\)$"
  expect "mux server --version" "$(clean "$MUX" --version)" "^llembas-tty-mux-server ${version//./\\.}"
fi

# A WezTerm that started us must not be passed on, nor talked to.
# (exec, so that the process id we keep is the server's own and stopping it stops the server)
(
  exec env -i PATH=/usr/bin:/bin HOME="$work/home" XDG_RUNTIME_DIR="$work/run" XDG_CONFIG_HOME="$work/cfg" \
    WEZTERM_PANE=77 WEZTERM_UNIX_SOCKET="$work/run/not-ours" WEZTERM_CONFIG_FILE="$work/nope.lua" \
    "$MUX"
) > "$work/server.txt" 2>&1 &
pid=$!
sock="$work/run/$APPDIR/sock"
for _ in $(seq 40); do
  [ -S "$sock" ] && break
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.25
done
if [ -S "$sock" ]; then ok "the server listens in its own runtime directory ($APPDIR)"; else bad "no socket at $sock; the server said: $(tail -c 600 "$work/server.txt"); in the runtime directory: $(cd "$work/run" && find . | head -20 | tr '\n' ' ')"; cat "$work/server.txt"; exit 1; fi

cli() { clean "$TTY" cli --no-auto-start "$@"; }
# shellcheck disable=SC2016  # the pane's shell expands these, not this one
pane="$(cli spawn --new-window -- sh -c 'printf "%s\n" "id=[$'"$P"'_PANE]" "tty=[$LLEMBAS_TTY]" "exe=[$'"$P"'_EXECUTABLE]" "sock=[$'"$P"'_UNIX_SOCKET]" "term=[$TERM_PROGRAM]" "wez=[${WEZTERM_PANE-unset}/${WEZTERM_UNIX_SOCKET-unset}]"; exec cat')"
expect "cli spawn gives a pane id" "$pane" '^[0-9]+$'
sleep 1
# One value a line, and the lines joined again: a pane is 80 columns wide and wraps a long path,
# which is the pane's doing and not what is under test.
text="$(cli get-text --pane-id "$pane" | tr -d '\n')"
expect "the pane knows its own id" "$text" "id=\[$pane\]"
expect "TERM_PROGRAM stays WezTerm" "$text" 'term=\[WezTerm\]'
if [ "$P" = LLEMBAS_TTY ]; then
  expect "LLEMBAS_TTY is our version" "$text" "tty=\[${version//./\\.}\]"
  expect "LLEMBAS_TTY_EXECUTABLE is the launcher" "$text" "exe=\[$BIN/llembas-tty\]"
  expect "the socket variable is ours" "$text" "sock=\[$sock\]"
  expect "WezTerm's variables are not passed on" "$text" 'wez=\[unset/unset\]'
fi

# What the LLeMbas CLI's terminal tools do: type into a pane, read it back.
printf 'typed by the cli\n' | cli send-text --pane-id "$pane" --no-paste
sleep 0.5
expect "send-text --no-paste arrives, get-text reads it" "$(cli get-text --pane-id "$pane")" 'typed by the cli'
expect "cli list shows the pane" "$(cli list)" "(^|[^0-9])$pane([^0-9]|$)"

kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
if kill -0 "$pid" 2>/dev/null; then bad "the server did not stop"; else ok "the server stops when told"; fi
pid=""

if [ "$P" = LLEMBAS_TTY ]; then
  # The built-in configuration applied the layer: its keys are bound. And a person's own file
  # in our own directory is the one read; --skip-config gives the plain terminal.
  # (show-keys is the gui binary's; it needs its libraries but no display.)
  if keys="$(clean "$TTY" show-keys --lua 2>"$work/keys-err.txt")"; then
    expect "built-in configuration binds the ask key" "$keys" "llembas-ask"
    plain="$(clean "$TTY" --skip-config show-keys --lua 2>/dev/null)"
    if printf '%s' "$plain" | grep -q llembas-ask; then bad "--skip-config still has the layer"; else ok "--skip-config is the plain terminal"; fi
    mkdir -p "$work/cfg/llembas-tty"
    cat > "$work/cfg/llembas-tty/llembas-tty.lua" <<'LUA'
local wezterm = require 'wezterm'
local config = wezterm.config_builder()
require('llembas').apply(config, { keys = { ask = { key = 'F9', mods = 'NONE' }, resume = false } })
return config
LUA
    own="$(clean "$TTY" show-keys --lua 2>"$work/keys-err.txt")"
    expect "a person's own file in our directory is read, and require 'llembas' works there" "$own" "F9"
    # The terminal's own drawing part is there for the layer (wezterm.llembas), takes what the
    # layer tells it, and the layer applied over it still binds its keys.
    cat > "$work/cfg/llembas-tty/llembas-tty.lua" <<'LUA'
local wezterm = require 'wezterm'
local config = wezterm.config_builder()
local n = wezterm.llembas
local out = { 'module=' .. type(n) }
if type(n) == 'table' then
  for _, name in ipairs { 'ask_line', 'configure', 'notice', 'hint', 'status', 'complete_status', 'data_dir', 'set_private', 'command_ended', 'clear_history' } do
    out[#out + 1] = name .. '=' .. type(n[name])
  end
  local ok, err = pcall(n.configure, {
    suggestions = true, highlight = true, ai_complete = false, cli = '/opt/x/lembas', ac_model = 'local/fast',
    ac_timeout_ms = 4000, ac_debug = true, input_mark = true, history = true, history_max = 10,
    colors = { ghost = 8, command = '#00ff00', unknown = false },
  })
  out[#out + 1] = 'configure=' .. tostring(ok) .. (ok and '' or (' ' .. tostring(err)))
  local ok2 = pcall(n.set_private, 3, true)
  out[#out + 1] = 'set_private=' .. tostring(ok2)
  -- a word that stands, set and taken away again; the autocomplete in words
  local ok3, err3 = pcall(function()
    n.hint(3, 'Enter runs', true, 4)
    n.hint(3, nil)
    -- where a pane's shell stands, and that it is no longer followed
    n.status(3, '77.5', 4, 'prompt', wezterm.home_dir)
    n.status(3, nil)
  end)
  out[#out + 1] = 'hint=' .. tostring(ok3) .. (ok3 and '' or (' ' .. tostring(err3)))
  local ok4, status = pcall(n.complete_status)
  status = ok4 and tostring(status) or ''
  out[#out + 1] = 'status=' .. tostring(status:find('engine: /opt/x/lembas', 1, true) ~= nil
    and status:find('model: local/fast', 1, true) ~= nil
    and status:find('given 4000 ms', 1, true) ~= nil
    and status:find('AI autocomplete (or AI) is off', 1, true) ~= nil
    and status:find('the next request is given 20000 ms', 1, true) ~= nil
    and status:find('not yet', 1, true) ~= nil)
  local ok5, dir = pcall(n.data_dir)
  out[#out + 1] = 'data_dir=' .. tostring(ok5 and type(dir) == 'string' and dir:sub(1, 1) == '/')
end
require('llembas').apply(config, { autocomplete = true })
local f = io.open(wezterm.home_dir .. '/native.txt', 'w')
f:write(table.concat(out, ' '))
f:close()
return config
LUA
    native_keys="$(clean "$TTY" show-keys --lua 2>"$work/keys-err.txt")"
    native="$(cat "$work/home/native.txt" 2>/dev/null)"
    expect "wezterm.llembas is there, with every function the layer uses" "$native" '^module=table ask_line=function configure=function notice=function hint=function status=function complete_status=function data_dir=function set_private=function command_ended=function clear_history=function configure=true set_private=true hint=true status=true data_dir=true$'
    expect "the layer applies over it" "$native_keys" "llembas-ask"
    if [ -e "$work/home/.local/share/llembas-tty/command-history" ]; then bad "a command history was written though no command ran"; else ok "no command history is written before a command ran"; fi
  else
    bad "show-keys did not run: $(head -5 "$work/keys-err.txt")"
  fi
fi

[ "$failed" -eq 0 ] && echo "smoke: all passed"
exit "$failed"
