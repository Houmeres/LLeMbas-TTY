-- LLeMbas TTY: the configuration used when the person has none of their own
-- ($XDG_CONFIG_HOME/llembas-tty/llembas-tty.lua or ~/.llembas-tty.lua).
-- It is the terminal's defaults with the LLeMbas layer applied. A person's
-- own file starts from the same four lines.
local wezterm = require 'wezterm'
local config = wezterm.config_builder()
require('llembas').apply(config)
return config
