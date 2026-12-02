# Changelog

What changed in each release of LLeMbas TTY. WezTerm's own changes are in
`docs/changelog.md`, as upstream keeps them.

## 1.0.0-beta.5 — 2026-12-02

### Fixed

- **AI autocomplete never asked.** The terminal started the engine without the pane's
  directory, which the engine requires: the directory was taken from what the shell
  integration reports (`file://<host><directory>`) in a way that fails for every address
  that names a host — which is every one the integration writes. The engine ended with a
  usage error, its error output was discarded, and nothing was shown: no suggestion, no
  request to the server, no word about it. The directory is now read correctly (so are the
  paths that the highlighting marks as existing, which had the same fault for relative
  paths), and when there is none the person's home is given.
- **What an attempt gave is never silent.** The engine's own sentence — not logged in, no
  model chosen, a timeout — is kept and shown by *LLeMbas: autocomplete status*, and written
  to the terminal's log.
- **The engine is given time.** It was stopped after 2.5 seconds, before a model on the
  person's own machine could be loaded for its first answer; and a request that is closed
  stops the loading. Now eight seconds by default (an option: `autocomplete_timeout_ms`), and
  twenty for the first request after autocomplete is switched on or its model changes.
- The autocomplete model chosen in the terminal is passed to the engine with each request.
- **What LLeMbas asks stands until it is answered.** The word at the cursor's row that says
  an approval or a question waits, with its keys, was gone after four seconds; it now stays
  for as long as the display asks, moves with you to another pane of the tab, and goes when
  it is answered or the display closes.

### Added

- **Settings are remembered, for this machine and for a working directory.** Every switch
  and choice — AI, AI autocomplete, suggestions, highlighting, mode, chat model,
  autocomplete model, display width — is in the command palette twice: *— here* for the
  pane's directory, *— everywhere* for the machine; the directory's own wins. A key keeps
  the choice where this directory's settings already are. The settings of the active pane's
  directory apply, and follow you from directory to directory. Kept by the LLeMbas CLI
  (`lembas terminal settings`, CLI 2.0.0-beta.20 or newer) in its own directory on this
  machine; with an older CLI a choice holds until the terminal closes, said once. The
  options in the configuration file are the starting values: a value set through the
  terminal wins.
- **LLeMbas: settings** — what applies in this pane and where each value comes from, with a
  line that forgets the directory's own.
- **LLeMbas: autocomplete status** — whether the AI's autocomplete is on and by whose
  choice, the engine and model it would use, and the last attempts: when, for which line,
  how long, and what came back.
- **LLeMbas: display width** — the display's part of the pane.
- **Manual mode without an approval card** (with a CLI that places commands, 2.0.0-beta.20
  or newer): the command is put at your prompt and not entered; a dimmed hint — *Enter runs
  · edit freely · Ctrl+C dismisses* — is drawn beside it, or on the empty row below, never
  over it, and goes when you have decided. Nothing of the hint is written to the pane.
- **The input mark.** With AI on, the terminal writes beside each pane's status record
  whether anything stands on the input line of that prompt (`pane-<n>.input`: the record's
  id and seq, `typed=0` or `1` — never the text). By it LLeMbas places a command only at an
  empty prompt, whatever the prompt looks like, and never adds to what you typed.
- With an engine that knows `--debug` (contract 3), *autocomplete status* also shows what
  the engine said of each of its decisions at the newest attempt.

### For developers

- `llembas-line` gains `complete`: whether a line is asked about and why not, the directory
  in a reported address, one request at a time, the engine's command line and its run, and
  the attempts in words — tested in CI with a stand-in engine that records its arguments,
  its input and its environment.
- `llembas-line` gains `mark` (the input mark's text and file).
- `wezterm.llembas.hint`, `.status`, `.complete_status`, `.data_dir`; `configure` takes
  `ac_model`, `ac_timeout_ms`, `ac_debug` and `input_mark`.

## 1.0.0-beta.4 — 2026-12-02

### Changed

- **LLeMbas in the terminal, not a terminal that starts LLeMbas.** The LLeMbas CLI's own
  interface is no longer opened in a split. You ask at your own prompt, the answer shows in
  the terminal's display on the right, and what the agent does in a shell is typed into your
  pane. The CLI is the engine behind it; `Ctrl+Shift+S` opens the CLI itself, whole, in a new
  tab. Asking needs LLeMbas CLI 2.0.0-beta.19 or newer; with an older one the terminal says
  so, with how to update.
- **The ask line is in place of your shell's line** (`Ctrl+Shift+A`), not a prompt at the top
  of the window: it names the model and the mode, `Enter` sends, `Escape` or the key again
  leaves it, and your shell's line is untouched.
- The display is a third of the pane's width (option `display.width`), and the keyboard stays
  in your shell when it opens.
- Keys: `Ctrl+Shift+S` opens the CLI in a tab (it started a session in a split),
  `Ctrl+Shift+D` shows and hides the display. *Resume a session* is gone from the terminal:
  a tab keeps its conversation, and the CLI in a tab has its own session list. The options
  `split` and `new_session_in`, and the keys `new_session`, `resume` and `toggle_display`,
  are gone with it.
- *Log in* and *set up* open in a tab.
- AI autocomplete (`autocomplete = true`) is drawn by the terminal, in every shell. The one
  the shell integration drew is `autocomplete = 'shell'`.

### Added

- **AI on and off**: the option `ai`, and `Ctrl+Shift+I` at any moment. Off: the LLeMbas keys
  do nothing, nothing is started, read or sent.
- **Approvals from your own pane**: `Ctrl+Shift+Y` allows, `Ctrl+Shift+J` denies,
  `Ctrl+Shift+G` stops the turn; what LLeMbas asks is said at your cursor. Palette entries
  for *approve always*, *new conversation*, *choose model*, *choose autocomplete model* and
  *choose mode* (manual, auto). The terminal has its own two models, kept by the CLI.
- **Suggestions on the shell's line, drawn by the terminal**: the rest of the line from the
  commands the terminal has seen you run, dimmed after the cursor; `Right` or `End` takes it,
  `Alt+Right` one word. Needs the shell integration; works in bash and zsh alike.
- **The command line in colours**, drawn by the terminal: the command when it exists,
  options, strings, variables, the signs between commands, comments, paths that exist.
- **The terminal's own command history** for those suggestions, in
  `~/.local/share/llembas-tty/command-history`, yours alone, never sent anywhere. Not kept: a
  line that starts with a space, a command that was not found, anything from a private pane.
  *LLeMbas: clear command history* removes it; `history = { enabled = false }` keeps none.
- **The pane's status record**: the shell integration says at every prompt, and when a
  command starts, where the shell stands and how the last command ended. LLeMbas waits for
  it after typing a command.
- Options `suggestions`, `highlight`, `history`, `colors`, `mode`, `display`; palette
  switches for suggestions, highlighting and AI autocomplete.

## 1.0.0-beta.3 — 2026-12-02

### Changed

- **The terminal carries no LLeMbas CLI of its own any more.** It uses the `lembas` you have —
  on `PATH`, or in `~/.local/bin` where its installer puts it — the same one you use outside the
  terminal, updated by itself. The package is smaller by that copy.
- The CLI that 1.0.0-beta.1 and 1.0.0-beta.2 kept in `/usr/lib/llembas-tty/` is removed by the
  update. If it was the only one you had: run the set-up below once, and log in again.

### Added

- **Set-up: the CLI and LLeMbas IDE installed when they are missing.** The palette entry
  *LLeMbas: set up (CLI and IDE)*, or `llembas-tty-setup` in a shell, says what is missing and
  asks before installing each, for your user only. It runs each product's own installer from
  its own release, and only after checking it against the LLeMbas release key. A beta terminal
  installs the newest betas.
- **LLeMbas IDE from the terminal**: `Ctrl+Shift+E`, or *LLeMbas: open LLeMbas IDE here*, opens
  the editor in a new tab in the pane's directory. Option `ide` for its path, key `keys.ide`.

## 1.0.0-beta.2 — 2026-12-02

### Changed

- **A quiet window by default.** No tab bar while a window has one tab; with more, a plain line
  of text at the bottom instead of a strip in the window's frame. Tabs are opened, closed and
  walked by keys as before. This is the built-in configuration only: your own file decides for
  itself. The session bar sits in that line, so with one tab it is not shown.

### Fixed

- The `.deb` file is named by the version as written (`llembas-tty_1.0.0-beta.2_amd64.deb`). In
  1.0.0-beta.1 its name carried Debian's `~`, which a forge's upload turns into a dot, so the
  release's `SHA256SUMS` named a file that was not there under that name.

## 1.0.0-beta.1 — 2026-12-02

### Added

- Carries LLeMbas CLI 2.0.0-beta.18, the first with what the terminal needs from it (session
  state for the bar, terminal context, the pane tools, a shell line completed).

- Forked from WezTerm (`wezterm/wezterm`, `main` at `1026152aa`), with its full
  history, so that upstream can be merged in; `UPSTREAM` names the upstream
  commit last merged.
- **Its own identity**, so that it installs and runs beside WezTerm and shares
  nothing with it: the commands `llembas-tty`, `llembas-tty-gui` and
  `llembas-tty-mux-server`; the configuration in
  `~/.config/llembas-tty/llembas-tty.lua` or `~/.llembas-tty.lua`; its own
  data, cache and runtime directories; the window class and application id
  `eu.llembas.tty`; its own desktop entry and icon. WezTerm's configuration
  files and `WEZTERM_*` variables are neither read nor passed on, and neither
  program connects to the other's panes.
- Panes get `LLEMBAS_TTY` (the version), `LLEMBAS_TTY_PANE` and
  `LLEMBAS_TTY_EXECUTABLE`; `TERM_PROGRAM` stays `WezTerm`, which programs
  detect features by. `--version` shows our version and the WezTerm version it
  is based on.
- **The LLeMbas layer**, built into the binary as `require 'llembas'` and
  applied by a built-in configuration when you have no file of your own:
  - *Ask the model* (`Ctrl+Shift+A`): a one-line prompt; the question goes to
    the tab's LLeMbas pane, or to a new one opened beside yours, together with
    the last commands of your pane and the end of their output.
  - *Ask about this screen*, *new session here* (`Ctrl+Shift+S`), *resume a
    session* (`Ctrl+Shift+O`), *toggle side display* (`Ctrl+Shift+D`), *private
    pane on/off* (`Ctrl+Shift+H`) and *log in*, all in the command palette too.
  - A session bar with the model, mode, state and context of the LLeMbas pane
    you are in, and a mark on a tab in which LLeMbas waits for you.
  - Every key and every part can be changed or turned off in
    `require('llembas').apply(config, { … })`.
- **A plain terminal by default.** Nothing is started, read or sent until you
  press one of those keys. A private pane, a password prompt and a pane on
  another machine are never passed on; a full-screen program only when asked.
- **Shell integration** for bash and zsh, active only inside LLeMbas TTY:
  command and output marks (WezTerm's own script), and prompt autocomplete —
  ghost text in zsh, a key in bash — off unless `autocomplete = true`.
- **Packages**: a `.deb` and a tarball for Linux x86-64, built by CI, carrying
  the LLeMbas CLI pinned in `llembas-cli.version` and verified against its
  release key.

### Changed

- The check for updates is off by default: it asked GitHub about WezTerm's
  releases, which are not this program's.
