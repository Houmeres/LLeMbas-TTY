# shellcheck shell=sh
# LLeMbas TTY: installed as /etc/profile.d/llembas-tty.sh. Does nothing outside LLeMbas TTY.
if [ -n "${LLEMBAS_TTY-}" ] && [ -r /usr/share/llembas-tty/shell/llembas-tty.sh ]; then
  # shellcheck source=/dev/null
  . /usr/share/llembas-tty/shell/llembas-tty.sh
fi
