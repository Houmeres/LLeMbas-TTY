# shellcheck shell=sh
# LLeMbas TERM: installed as /etc/profile.d/llembas-term.sh. Does nothing outside LLeMbas TERM.
if [ -n "${LLEMBAS_TERM-}" ] && [ -r /usr/share/llembas-term/shell/llembas-term.sh ]; then
  # shellcheck source=/dev/null
  . /usr/share/llembas-term/shell/llembas-term.sh
fi
