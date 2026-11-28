# LLeMbas TTY

**A terminal that is also an agent.** LLeMbas TTY is a fork of
[WezTerm](https://github.com/wezterm/wezterm) with LLeMbas built in. By default
it is an ordinary terminal and nothing leaves the machine. When you ask, it
can attach a LLeMbas session to a pane:

- **Ask the model** from a key, without the line reaching your shell; the
  answer shows in a side display.
- **The model sees what is happening**: the commands you ran, their exit
  status and the end of their output, and where you are — as you allow it.
- **It can act in the terminal**: run a command in your pane, asked first.
- **Autocomplete in the prompt**, as ghost text, with its own switch and model.
- **Session bars and displays** — files, commands, changes and pictures — and
  inline images.

The agent is the [LLeMbas CLI](https://github.com/LLeMbas/LLeMbas-CLI),
unchanged; the package installs it, with Neovim and the LLeMbas editor plugin.
It logs in to your own LLeMbas server and uses that server's models.

**State:** just forked; nothing above is built yet. Version in `VERSION`,
changes in `CHANGELOG.md`. MIT, like WezTerm — see `LICENSE.md`.

---

# Wez's Terminal

<img height="128" alt="WezTerm Icon" src="https://raw.githubusercontent.com/wezterm/wezterm/main/assets/icon/wezterm-icon.svg" align="left"> *A GPU-accelerated cross-platform terminal emulator and multiplexer written by <a href="https://github.com/wez">@wez</a> and implemented in <a href="https://www.rust-lang.org/">Rust</a>*

User facing docs and guide at: https://wezterm.org/

![Screenshot](docs/screenshots/two.png)

*Screenshot of wezterm on macOS, running vim*

## Installation

https://wezterm.org/installation

## Getting help

This is a spare time project, so please bear with me.  There are a couple of channels for support:

* You can use the [GitHub issue tracker](https://github.com/wezterm/wezterm/issues) to see if someone else has a similar issue, or to file a new one.
* Start or join a thread in our [GitHub Discussions](https://github.com/wezterm/wezterm/discussions); if you have general
  questions or want to chat with other wezterm users, you're welcome here!
* There is a [Matrix room via Element.io](https://matrix.to/#/#wezterm:matrix.org)
  for (potentially!) real time discussions.

The GitHub Discussions and Element/Gitter rooms are better suited for questions
than bug reports, but don't be afraid to use whichever you are most comfortable
using and we'll work it out.

## Supporting the Project

If you use and like WezTerm, please consider sponsoring it: your support helps
to cover the fees required to maintain the project and to validate the time
spent working on it!

[Read more about sponsoring](https://wezterm.org/sponsor.html).

* [![Sponsor WezTerm](https://img.shields.io/github/sponsors/wez?label=Sponsor%20WezTerm&logo=github&style=for-the-badge)](https://github.com/sponsors/wez)
* [Patreon](https://patreon.com/WezFurlong)
* [Ko-Fi](https://ko-fi.com/wezfurlong)
* [Liberapay](https://liberapay.com/wez)
