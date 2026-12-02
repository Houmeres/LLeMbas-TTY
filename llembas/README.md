# The LLeMbas layer — developer notes

Everything LLeMbas TTY adds to WezTerm lives in this directory, in `scripts/`
and in one workflow file. WezTerm's own files are changed as little as
possible, and each changed block carries a `LLeMbas TTY:` comment, so that
merging upstream stays cheap (`git grep -n 'LLeMbas TTY:'` lists them all).

```
llembas/
  lua/default-config.lua      the configuration used when a person has none
  lua/llembas/init.lua        the layer: keys, palette, events, panes, files
  lua/llembas/core.lua        every decision, as pure functions (no terminal needed)
  tests/run.lua               tests of both, against tests/fake_wezterm.lua
  tests/smoke.sh              headless test of built binaries (CI)
  shell/                      shell integration: zones, cwd, prompt autocomplete
  packaging/                  desktop file, appdata, icons, package.sh (.deb, tarball)
  setup/llembas-tty-setup     installs the LLeMbas CLI and LLeMbas IDE when missing, verified
  ci/                         disable-upstream-workflows.sh
scripts/
  test-lua.sh                 run tests/run.lua with lua5.4, lua, luajit or nvim -l
  hygiene.sh                  nothing private in what the fork adds
.github/workflows/llembas-tty.yml
```

## How the layer gets into the terminal

`config/src/llembas.rs` compiles the Lua files in as text (`include_str!`)
and puts a loader for each into `package.preload` of every Lua context, so
`require 'llembas'` works in any configuration file and no file has to be
installed. With no configuration file, `Config::try_builtin`
(`config/src/config.rs`) evaluates `lua/default-config.lua` instead of using
the bare defaults. `--skip-config` (`-n`) still gives the plain terminal with
no layer at all.

A new Lua module must be added to `MODULES` in `config/src/llembas.rs`.

## Rules the layer keeps

- **Nothing happens unasked.** `apply()` binds keys, adds palette entries and
  registers event handlers. It starts no process and reads no pane. The
  session bar reads only user variables (what a program set with OSC 1337
  `SetUserVar`), never text.
- **Everything from a pane or a model is text.** User variables, command
  output, titles, session lists and completions go through `core.clean`
  (control characters removed, invalid UTF-8 replaced) and are capped before
  they are shown, written or sent. Nothing is evaluated, nothing is passed
  through a shell: processes are started with an argument list.
- **Decisions are in `core.lua`, calls in `init.lua`.** A change to what the
  layer decides comes with a test in `tests/run.lua`.
- **Lua 5.1 and 5.4.** The terminal embeds Lua 5.4; the tests also run under
  LuaJIT. Write the subset both have (no `goto`, `//`, bitwise operators,
  `<const>`, `utf8`, `table.unpack` without a fallback).

## The contract with the LLeMbas CLI

The agent is the LLeMbas CLI, unchanged in role. The terminal drives it:

| The terminal | The CLI |
|---|---|
| reads user variables `lembas_session`, `lembas_title`, `lembas_model`, `lembas_mode`, `lembas_effort`, `lembas_state` (`idle`, `waiting`, `thinking`, `tools`, `writing`, `asking`), `lembas_context` (percent), `lembas_tokens`, `lembas_spend` | sets them with OSC 1337 `SetUserVar` |
| starts `lembas --terminal-context <file>` in a new pane, or writes `/terminal-context <file>` + Enter into a running session | reads the file, deletes it |
| writes the question as a bracketed paste + Enter, once the session reports `lembas_state=idle` | takes it as a prompt |
| exports `LLEMBAS_TTY` (version), `LLEMBAS_TTY_PANE`, `LLEMBAS_TTY_EXECUTABLE` to every pane | its terminal tools run `$LLEMBAS_TTY_EXECUTABLE cli send-text --pane-id N --no-paste` and `cli get-text --pane-id N` |
| shell integration pipes the line so far to `lembas complete --shell <zsh\|bash> --cwd <dir> --timeout-ms 2500` | prints only the rest of the line; nothing means no suggestion |
| runs `lembas sessions --json` for the resume list (falls back to `/sessions` in a new session) | prints a list of objects with `id`, and `title`, `model`, `root` |

The context file is JSON, mode 0600, in the terminal's runtime directory,
named `context-<unix seconds>-<random>.json`:

```json
{ "version": 1, "pane": 3, "cwd": "/home/me/project", "shell": "zsh",
  "blocks": [ { "command": "make test", "exit": null, "output": "…tail…" } ],
  "screen": "…only when the shell marks no commands…" }
```

`exit` is always `null` today: WezTerm's Lua interface does not expose the
exit status that OSC 133 `D` carries. Files older than ten minutes are
removed the next time one is written.

Whether a CLI is new enough is decided in exactly one function,
`core.cli_supports_terminal`, today by comparing `lembas --version` with
`core.MIN_CLI_VERSION`.

## Checking a change without building

```
scripts/test-lua.sh --all      # the layer, with every Lua found
scripts/hygiene.sh
rustfmt --check --edition 2018 <file>     # for a Rust file you touched
shellcheck llembas/shell/*.sh llembas/shell/autocomplete.bash; zsh -n llembas/shell/autocomplete.zsh
```

The terminal itself is built by CI only. `llembas/tests/smoke.sh <dir>` runs
against built binaries with no display: names, directories, variables, the
built-in layer and the `cli` commands the LLeMbas CLI uses.

## The GitHub repository that builds it

`.github/workflows/llembas-tty.yml` is the only workflow that is ours.
WezTerm's workflow files are left exactly as they are; on our repository
they are switched off as a repository setting:

```
llembas/ci/disable-upstream-workflows.sh <owner>/<repository>
```

once, and again after an upstream merge that adds a workflow file. What the
repository needs:

- Actions enabled, with GitHub-hosted `ubuntu-22.04` runners (a build takes
  the better part of an hour; a private repository pays for the minutes).
- The submodules reachable: `deps/freetype/*` and `deps/harfbuzz/harfbuzz`
  are public GitHub repositories, fetched by `actions/checkout`.
- The whole history, tags included: the hygiene check needs the commit named
  in `UPSTREAM`, and a release needs the signed tag object for its notes.
- No secret: the workflow uses only the `GITHUB_TOKEN` it is given, with
  `contents: write` for the release. Nothing else is fetched: the package
  carries neither the LLeMbas CLI nor LLeMbas IDE (`setup/llembas-tty-setup`
  installs them on a person's machine, checked against the release key).
- Workflow permissions that allow `contents: write` (Settings → Actions →
  General → Workflow permissions), or the release step is refused.

## Merging upstream

```
git fetch upstream && git merge upstream/main     # never a rebase
git rev-parse upstream/main > UPSTREAM            # the hygiene check's base
git grep -n 'LLeMbas TTY:'                        # every block of ours, to re-check
scripts/test-lua.sh --all
```

Conflicts can only be in the blocks that grep lists. If upstream changes how
panes get their environment, how configuration files are found, or the Lua
API the layer calls (`pane:get_semantic_zones`, `get_text_from_semantic_zone`,
`get_user_vars`, `split`, `PromptInputLine`, `InputSelector`,
`update-status`, `format-tab-title`, `augment-command-palette`,
`user-var-changed`), re-read those blocks and `lua/llembas/init.lua`.

## Later

- **Neovim and the editor plugin in the package.** `package.sh` would take a
  pinned, checksum-verified Neovim release and the LLeMbas IDE plugin into
  `usr/lib/llembas-tty/nvim/`, with a launcher that sets its own
  `NVIM_APPNAME` so that a person's own Neovim configuration is not touched;
  one more `fetch-*.sh` with a pin file, as for the CLI.
- **AppImage.** Upstream's `ci/appimage.sh` assembles an AppDir from fixed
  names (`wezterm`, `org.wezfurlong.wezterm`); ours would be a copy with our
  names plus the CLI, built from the same tree `package.sh` stages.
- **macOS and Windows.** The identity is in place (bundle id, AppUserModelID,
  binary names); the packaging (`ci/deploy.sh`, the installer script, the
  `.app` directory's name and icon) still carries WezTerm's names, and the
  layer writes its context file with `chmod`, which Windows does not have.
- **fish.** Ghost text in fish means replacing its own autosuggestion, which
  it does not offer a hook for; a key binding like bash's
  (`commandline -i (… | lembas complete --shell fish)`) is the part that fits.
- **Ghost text drawn by the terminal** instead of by the shell would work in
  every shell and over ssh, and needs Rust in the renderer and the key path.
