# LLeMbas TERM: prompt autocomplete for zsh, as ghost text.
#
# While you type, the rest of the line is asked from LLeMbas
# (`lembas complete --shell zsh`, the line so far on stdin) and shown dimmed
# after the cursor. Right arrow or End takes it; any other key drops it.
# Nothing runs: you still press Enter yourself.
#
# Active only inside LLeMbas TERM. Loaded by llembas-term.sh when autocomplete is
# on (LLEMBAS_TERM_AUTOCOMPLETE=1), or source this file yourself.
#
# Nothing is sent: for an empty line, for a line that starts with a space, for
# a line of several lines, when the cursor is not at the end, or before you
# have paused typing (LLEMBAS_TERM_AUTOCOMPLETE_DELAY, hundredths of a second,
# default 35). A request still running when you type again is stopped.
#
# The request runs beside the line editor (a process substitution watched
# with `zle -F`), so typing never waits for it.

[[ -n ${LLEMBAS_TERM-} && -n ${ZSH_VERSION-} && -o interactive ]] || return 0
(( ${+__llembas_ac_loaded} )) && return 0
typeset -g __llembas_ac_loaded=1

zmodload zsh/system 2>/dev/null || return 0
zmodload zsh/zselect 2>/dev/null || return 0
autoload -Uz add-zle-hook-widget add-zsh-hook 2>/dev/null || return 0

typeset -g __llembas_ac_fd= __llembas_ac_pid= __llembas_ac_for= __llembas_ac_seen=
typeset -g __llembas_ac_text= __llembas_ac_hl= __llembas_ac_off=

__llembas_ac_stop() {
  if [[ -n $__llembas_ac_fd ]]; then
    zle -F $__llembas_ac_fd 2>/dev/null
    exec {__llembas_ac_fd}<&-
    __llembas_ac_fd=
  fi
  if [[ -n $__llembas_ac_pid ]]; then
    kill -TERM $__llembas_ac_pid 2>/dev/null
    __llembas_ac_pid=
  fi
}

__llembas_ac_clear() {
  if [[ -n $__llembas_ac_text ]]; then
    POSTDISPLAY=
    __llembas_ac_text=
  fi
  if [[ -n $__llembas_ac_hl ]]; then
    region_highlight=("${(@)region_highlight:#$__llembas_ac_hl}")
    __llembas_ac_hl=
  fi
}

__llembas_ac_request() {
  __llembas_ac_stop
  [[ -z $__llembas_ac_off ]] || return 0
  local line=$BUFFER cli=${LLEMBAS_TERM_CLI:-lembas}
  [[ -n $line && $line != ' '* && $line != *$'\n'* ]] || return 0
  (( CURSOR == ${#line} && ${#line} <= 2000 )) || return 0
  (( ${+commands[$cli]} )) || [[ -x $cli ]] || return 0

  __llembas_ac_for=$line
  local delay=${LLEMBAS_TERM_AUTOCOMPLETE_DELAY:-35} dir=$PWD
  exec {__llembas_ac_fd}< <(
    # our process id first, so that the request can be stopped
    print -r -- $sysparams[pid]
    # wait for a pause in the typing; a keystroke stops us here
    zselect -t $delay
    exec $cli complete --shell zsh --cwd $dir --timeout-ms 2500 2>/dev/null < <(print -rn -- $line)
  )
  # (as zsh-autosuggestions found: without a fork here, Ctrl+C can stop working)
  command true
  IFS= read -r -u $__llembas_ac_fd __llembas_ac_pid
  zle -F $__llembas_ac_fd __llembas_ac_ready
}

__llembas_ac_ready() {
  local fd=$1 rest=
  if [[ -z ${2-} || ${2-} == hup ]]; then
    IFS= read -r -u $fd rest
  fi
  zle -F $fd 2>/dev/null
  exec {fd}<&-
  __llembas_ac_fd= __llembas_ac_pid=

  # The line editor's variables can only be changed from a widget.
  zle __llembas_ac_show -- "$rest"
}

__llembas_ac_show() {
  local rest=${1-}
  # only for the line it was asked for, still unchanged
  [[ $BUFFER == $__llembas_ac_for ]] && (( CURSOR == ${#BUFFER} )) || return 0
  # what came back is a model's text: one line, no control characters, not endless
  rest=${rest//[[:cntrl:]]/}
  rest=${rest[1,500]}
  [[ -n $rest ]] || return 0

  __llembas_ac_text=$rest
  POSTDISPLAY=$rest
  __llembas_ac_hl="${#BUFFER} $(( ${#BUFFER} + ${#POSTDISPLAY} )) ${LLEMBAS_TERM_AUTOCOMPLETE_STYLE:-fg=8}"
  region_highlight+=("$__llembas_ac_hl")
  zle -R
}

# Before each redraw: when the line changed, the suggestion is for another
# line. Drop it and ask again.
__llembas_ac_redraw() {
  [[ $BUFFER == $__llembas_ac_seen ]] && return 0
  __llembas_ac_seen=$BUFFER
  __llembas_ac_clear
  __llembas_ac_request
}

__llembas_ac_finish() {
  __llembas_ac_stop
  __llembas_ac_clear
  __llembas_ac_seen=
}

__llembas_ac_take() {
  if [[ -n $__llembas_ac_text ]] && (( CURSOR == ${#BUFFER} )); then
    local text=$__llembas_ac_text
    __llembas_ac_clear
    BUFFER+=$text
    CURSOR=${#BUFFER}
    return 0
  fi
  return 1
}

__llembas_ac_forward_char() {
  __llembas_ac_take || zle .forward-char
}

__llembas_ac_end_of_line() {
  __llembas_ac_take || zle .end-of-line
}

# zsh-autosuggestions draws in the same place. With it loaded, ours stays off
# unless asked for by name (LLEMBAS_TERM_AUTOCOMPLETE_FORCE=1).
__llembas_ac_check() {
  add-zsh-hook -d precmd __llembas_ac_check
  if (( ${+functions[_zsh_autosuggest_start]} )) && [[ ${LLEMBAS_TERM_AUTOCOMPLETE_FORCE-} != 1 ]]; then
    __llembas_ac_off=1
    print -u2 -r -- "llembas-term: prompt autocomplete is off because zsh-autosuggestions is loaded (set LLEMBAS_TERM_AUTOCOMPLETE_FORCE=1 to use both)"
  fi
}

zle -N __llembas_ac_show
zle -N forward-char __llembas_ac_forward_char
zle -N end-of-line __llembas_ac_end_of_line
add-zle-hook-widget line-pre-redraw __llembas_ac_redraw
add-zle-hook-widget line-finish __llembas_ac_finish
add-zsh-hook precmd __llembas_ac_check
