-- LLeMbas TERM: the configuration used when the person has none of their own
-- ($XDG_CONFIG_HOME/llembas-term/llembas-term.lua or ~/.llembas-term.lua).
-- It is the terminal's defaults, a quiet tab bar, and the LLeMbas layer
-- applied. A person's own file starts from the first two lines and the
-- last two (README, *Configuration*); the three tab-bar lines are optional.
local wezterm = require 'wezterm'
local config = wezterm.config_builder()
-- A quiet window: no tab bar while there is one tab, and when there are more a plain line of
-- text at the bottom rather than a strip built into the window's frame. Tabs are opened, closed
-- and walked by keys (CTRL+SHIFT+T, CTRL+SHIFT+W, CTRL+TAB) whether the bar shows or not.
config.hide_tab_bar_if_only_one_tab = true
config.use_fancy_tab_bar = false
config.tab_bar_at_bottom = true
require('llembas').apply(config)
return config
