# shellcheck shell=bash
# LLeMbas TTY: shell integration for bash and zsh.
#
# Sourced from /etc/profile.d by the package; or source it from ~/.bashrc or
# ~/.zshrc (zsh does not read /etc/profile.d on every system):
#
#   [ -n "$LLEMBAS_TTY" ] && . /usr/share/llembas-tty/shell/llembas-tty.sh
#
# It does two things, and only inside LLeMbas TTY, only in an interactive shell:
#
# 1. Semantic zones and the working directory (OSC 133, OSC 7), by WezTerm's
#    own integration script, shipped beside this file as wezterm.sh. That is
#    what lets the terminal tell one command and its output from the next.
#    The WEZTERM_SHELL_SKIP_* variables documented in that file apply.
# 2. Prompt autocomplete, when it was turned on (`autocomplete = true` in the
#    LLeMbas layer's options exports LLEMBAS_TTY_AUTOCOMPLETE=1). Off by default.

if [ -z "${LLEMBAS_TTY-}" ]; then
  return 0
fi
# shellcheck disable=SC2166
if [ -z "${BASH_VERSION-}" -a -z "${ZSH_NAME-}" ]; then
  return 0
fi
case "$-" in
  *i*) ;;
  *) return 0 ;;
esac

if [ -n "${ZSH_NAME-}" ]; then
  # shellcheck disable=SC2296,SC2298  # zsh: the file being sourced
  __llembas_tty_dir="${${(%):-%x}:A:h}"
else
  __llembas_tty_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
fi
if [ -n "${LLEMBAS_TTY_SHELL_DIR-}" ]; then
  __llembas_tty_dir="$LLEMBAS_TTY_SHELL_DIR"
fi

# Not twice: a WezTerm installed beside us may have loaded the same script.
if ! typeset -f __wezterm_semantic_precmd >/dev/null 2>&1; then
  if [ -r "$__llembas_tty_dir/wezterm.sh" ]; then
    # shellcheck source=/dev/null
    . "$__llembas_tty_dir/wezterm.sh"
  fi
fi

if [ "${LLEMBAS_TTY_AUTOCOMPLETE-}" = "1" ]; then
  if [ -n "${ZSH_NAME-}" ] && [ -r "$__llembas_tty_dir/autocomplete.zsh" ]; then
    # shellcheck source=/dev/null
    . "$__llembas_tty_dir/autocomplete.zsh"
  elif [ -n "${BASH_VERSION-}" ] && [ -r "$__llembas_tty_dir/autocomplete.bash" ]; then
    # shellcheck source=/dev/null
    . "$__llembas_tty_dir/autocomplete.bash"
  fi
fi

unset __llembas_tty_dir
true
