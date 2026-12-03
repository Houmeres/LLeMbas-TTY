# Changelog

What changed in each release of LLeMbas TERM (called LLeMbas TTY up to 1.0.0-beta.5; the
entries of those releases say what was true then, old names included). WezTerm's own
changes are in `docs/changelog.md`, as upstream keeps them.

## Unreleased

## 1.0.0-beta.6 — 2026-12-03

### Renamed: LLeMbas TTY is now LLeMbas TERM

Everything that carried the old name carries the new one. **If you are upgrading, do these
in order:**

1. **Update the LLeMbas CLI first** — `lembas update` (2.0.0-beta.21 or newer). The terminal needs a CLI that knows
   it by its new name (the CLI's *terminal contract 4*). With an older CLI the terminal
   says so in words and nothing of LLeMbas works in it but the key that opens the CLI
   itself in a tab.
2. **Install the new package** — `sudo apt install ./llembas-term_<version>_amd64.deb`. It
   replaces `llembas-tty`: that package is removed in the same step (the new one declares
   `Replaces`, `Conflicts` and `Provides: llembas-tty`). From the tarball, unpack the new one
   and remove the old directory yourself.
3. **Change one line in `~/.zshrc`** (or `~/.bashrc`), if you had added the shell
   integration's line. The old line sources a file that no longer exists, behind a variable
   that is no longer set, so it silently does nothing — and in zsh there are then no
   suggestions, colours or status records. The new line:

   ```sh
   [ -n "$LLEMBAS_TERM" ] && . /usr/share/llembas-term/shell/llembas-term.sh
   ```

   `llembas-term-setup` prints it when it finds the old one (it does not edit your files).

What is renamed:

- **Commands:** `llembas-term`, `llembas-term-gui`, `llembas-term-mux-server`,
  `llembas-term-setup` (were `llembas-tty…`).
- **Package and files:** `llembas-term`; `llembas-term_<version>_<arch>.deb`,
  `llembas-term-<version>-linux-<arch>.tar.xz`; `/usr/lib/llembas-term/`,
  `/usr/share/llembas-term/`, `/etc/profile.d/llembas-term.sh`.
- **Application id and window class:** `eu.llembas.term` (desktop file, icon, appdata, X11
  class, Wayland app id, notifications). A launcher you pinned has to be pinned again.
- **Directories:** `llembas-term` for the configuration (`~/.config/llembas-term/llembas-term.lua`,
  or `~/.llembas-term.lua`), data, cache and the runtime directory.
- **What a pane sees:** `LLEMBAS_TERM` (the version), `LLEMBAS_TERM_PANE`,
  `LLEMBAS_TERM_EXECUTABLE`, `LLEMBAS_TERM_EXECUTABLE_DIR`, `LLEMBAS_TERM_STATUS_DIR`,
  `LLEMBAS_TERM_UNIX_SOCKET`, `LLEMBAS_TERM_CONFIG_FILE`, `LLEMBAS_TERM_CONFIG_DIR`. No
  `LLEMBAS_TTY…` is set any more, and one inherited from an old terminal that started this
  one is dropped. (`LLEMBAS_TTY_AUTOCOMPLETE` and `LLEMBAS_TTY_CLI` have no new name: the
  shell's own autocomplete they were for is gone, below.)
- **Between the terminal and the engine:** the status directory
  `<runtime directory>/llembas-term/status-<pid>/`, the status record's first line
  `llembas-term-status=1`, the input mark's `llembas-term-input=1`, and the user variable
  `llembas_term_status`.
- **The shell integration:** `llembas-term.sh` (and `LLEMBAS_TERM_SKIP_STATUS`).
- Not renamed: `require 'llembas'` in your configuration file, and `lembas` itself.

What is carried over, once, at the first start of the renamed terminal:

- **The terminal's own command history and the mark that you chose settings through the
  terminal** (`command-history`, `settings-chosen`) are copied from
  `~/.local/share/llembas-tty/` into `~/.local/share/llembas-term/`, when the new directory
  does not exist yet. The old files stay where they are, nothing that exists in the new
  place is written over, and the terminal's log says what was copied.
- **Your configuration file is read where it is.** While there is no file of the new name,
  `~/.config/llembas-tty/llembas-tty.lua` (or `~/.llembas-tty.lua`) is read, with the modules
  beside it, and the terminal tells you once per start to move it. It is not moved or copied
  for you.
- Your settings (model, mode, switches, by directory) are kept by the CLI and need nothing.
- Not carried over: recently used palette entries and emoji. The old package's
  `/etc/profile.d/llembas-tty.sh` stays until `sudo apt purge llembas-tty`, and does nothing.

### Security

- **Output in a pane could make the terminal type your question into a shell, with Enter.**
  The terminal took a pane for "the display" (or for a pane running LLeMbas) by variables
  that any program printing to a pane can set, and that stay set after LLeMbas was killed.
  A file shown on screen, a line of a log or a remote host could so have your next question
  — and the name of the file holding what your pane showed — written into a shell and
  entered there, or into a session on another machine. **Now the terminal trusts only what
  it started**: the display is the pane it opened itself, remembered by its id, and it is
  written to only while the LLeMbas CLI the terminal started is still the program in front
  of it, checked each time. What a pane says of itself is shown at most, never obeyed; from
  a pane that is not the display it is not even shown. The CLI's own interface in a tab is
  never written to by the ask line. A display whose engine ended is forgotten: the next
  question opens a new one and closes the old pane, and the shell that keeps a failed
  display's last sentence on screen no longer reads from the pane.

- **AI autocomplete sent secrets typed on the command line.** With AI autocomplete on, any
  line you paused on was sent for a completion — also `export SOME_KEY=…`, a password given
  to a database client, an `Authorization` header, a URL with a password in it. The terminal
  now looks at every line itself, before it goes anywhere: a line that looks as if it holds
  a secret is **not sent** (the autocomplete status says "not asked: the line looks like it
  holds a secret"), is **not kept in the terminal's command history** (a history file from
  an earlier version is cleaned of such lines when it is next read), and is **left out of
  what is passed on with a question**, together with its output; a line of output or of the
  screen that looks so is left out too. The README lists exactly what is recognised and what
  cannot be (*Secrets on a command line*).

- **What a pane says of its shell no longer decides anything that matters.** A shell
  reports where it stands both in a file and by a variable of the pane, and the variable can
  be printed by anything. It could put a command of its choice into your history — to be
  suggested back to you as if you had run it — and replace the record your own shell keeps.
  Now the file your shell writes itself, while that shell runs, is the authority: the
  variable never replaces it, and only it puts a command into the history, lets LLeMbas know
  your prompt is empty, or says how a command ended. Commands run on another machine over
  `ssh` are therefore no longer kept in the terminal's history.

- **Suggestions and the AI's autocomplete only at your shell's prompt.** What you type into
  a program a command started — a database client, a remote session — was coloured, offered
  suggestions and, with AI autocomplete on, sent for a completion. Now nothing is offered
  while your shell says a command runs, and the AI is asked only while the program in front
  of the pane is a shell.

- **Taking a suggestion takes exactly what you saw.** A suggestion too long for the row is
  taken up to where it was cut, characters that are drawn as nothing (zero-width, the ones
  that turn text around) are never in a suggestion or the history, and no suggestion is
  taken while a key you pressed is not on the screen yet.

- **The shell's own autocomplete is gone** (`autocomplete = 'shell'`). It could not know
  that a pane was made private or that AI was switched off, and went on sending what you
  typed. The terminal draws the AI's suggestion itself; `'shell'` now turns nothing on, and
  the log says so.

- **An answer goes to what you were shown.** The keys that allow or deny answered whatever
  LLeMbas asked at the moment the key arrived. Now a request that changed a moment before
  is not answered (you are told to read it again), and with a LLeMbas CLI that numbers what
  it asks the number goes with the answer, so that it cannot be taken for another. A
  request too long to show says that the rest is in the display.

- **With AI off, the LLeMbas CLI is not started.** It still was, to read your settings and
  to keep a choice. Now the one thing that starts it with AI off is the AI switch itself;
  every other choice made then holds until the terminal closes. The README says exactly what
  still works.

- **A terminal started from a pane of another keeps its own status records.** It used to
  take over the first terminal's directory, so that each could read the other's shells and
  input marks. Each terminal now always uses its own.

- **The set-up program refuses to run as root, and refuses a signed release of another
  version.** A release whose signed `SHA256SUMS` names its product and version must name the
  one that was asked for, so that an older signed release cannot be passed off as the newest.

- **The packages are built with the least the build needs.** Only the step that publishes a
  release may write to the repository, and only for a tag, after the build passed; every
  step of the build is pinned to the exact code it was checked with.

### Added

- **`Ctrl+Tab` on the ask line switches the mode**, manual ↔ auto. What stands before your
  question says so at once, the question you are about to send is answered in it, a running
  display is told, and the choice is remembered like a mode picked from the list (for this
  directory where it has settings of its own, else for the machine). Anywhere but the ask
  line `Ctrl+Tab` is the next tab, as before.
- **`Ctrl+Shift+M` opens the list of chat models, `Ctrl+Alt+M` the list of autocomplete
  models** — the lists behind the palette entries, as keys. Neither chord did anything
  before. Both work from the ask line: the list opens over it, and when it closes the ask
  line is still there with your text and, for the chat model, with the model you chose.
- **The keys LLeMbas IDE has too go to it while it is in front.** `Ctrl+Shift+A`, `Ctrl+Tab`,
  `Ctrl+Shift+M`, `Ctrl+Alt+M`, `Ctrl+Alt+A`, `Ctrl+Shift+I`, `Ctrl+Shift+G`, `Ctrl+Shift+Y`,
  `Ctrl+Shift+J`, `Ctrl+Alt+Shift+Y`, `Ctrl+Shift+E`, `Ctrl+Shift+D`, `Ctrl+Shift+P`,
  `Alt+Left`, `Alt+Right`: in a pane where LLeMbas IDE runs (it says so itself, with the
  pane's user variable `llembas_ide`), the terminal does not act on them and sends them on,
  told apart from their plain cousins. The terminal's other keys work there as everywhere;
  its command palette is also on `Ctrl+Shift+Alt+P`, which is never handed on.
  `ide_keys = false` keeps every key with the terminal.
- **The kitty keyboard protocol for programs that ask for it** (`enable_kitty_keyboard`, set
  by the built-in configuration and by `apply` unless your own file sets it;
  `kitty_keyboard = false` leaves it off). A program that does not ask gets its keys exactly
  as before.

### Fixed

- **Asking from a full-screen program lost the question.** In an editor or a pager, with
  nothing of the screen asked about, the terminal handed LLeMbas an empty context, which it
  refuses: the display did not start and the question was dropped. Now the question goes
  alone. And when a display cannot start or ends before it took a question, the ask line
  opens again with your question on it and what LLeMbas said.
- **The ask line opens at once.** It waited for the LLeMbas CLI to say what model and
  settings apply, and what you typed meanwhile went to your shell. Now it opens first and
  the model in front of the question follows.
- **A question LLeMbas asks you is answered on the ask line** — a number, `n` to skip, or
  your words. The notice named the allow and deny keys, which do not answer a question.
- **Each pane follows its own directory's settings.** With two windows in two directories
  the terminal switched back and forth between their settings every second and asked the AI
  again each time.
- **A question asked while the display starts keeps its context**, and context files that
  were never handed over are removed, at once where the terminal knows of them, else within
  ten minutes — not only when the next question is asked.
- **After `lembas update` the terminal sees the new CLI** within a minute, and at once when
  it had found the old one lacking — no restart needed.
- **A shell reached with `ssh` inside a pane is named as that machine's** in what goes with
  a question (with a LLeMbas CLI that reads it), and the display opens in a directory of
  this machine. The context also says how each command ended, where the shell said so.
- **Typing is not slowed by slow disks.** Whether a command exists is looked up in a listing
  of each `PATH` directory, read once a minute, not by a look at the disk for every
  character; nothing on a network or automounted file system is looked at; the history and
  the input mark are written by a thread of their own.
- **A notice of a display that was closed is taken away at once.**
- Texts: the chat model is called that everywhere (*LLeMbas: choose chat model*); "the
  LLeMbas CLI's own choice" where it said "the engine's own choice"; a CLI too old to say
  what it can do is told so with the key that still works (it named a version that was not
  enough); the message for a part only the window has says that; `--help` names the
  terminal's own configuration file.

### Changed

- **The terminal needs the engine's terminal contract 4.** A CLI from before it is not used
  as the display, for the lists of models or for remembering settings; the terminal names
  the CLI's version and contract and says `lembas update`. *LLeMbas: autocomplete status*
  says the same.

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
