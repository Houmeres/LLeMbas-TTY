-- LLeMbas TTY: the LLeMbas layer.
--
--   local wezterm = require 'wezterm'
--   local config = wezterm.config_builder()
--   require('llembas').apply(config)            -- or apply(config, { … })
--   return config
--
-- A plain terminal by default: applying the layer binds keys, adds entries to
-- the command palette and registers event handlers, and that is all. No
-- process is started, no text of any pane is read and nothing leaves the
-- machine until the person presses one of those keys or picks one of those
-- entries. The session bar reads only the variables that a program in the
-- pane set for the terminal (OSC 1337 SetUserVar), never the pane's text.
--
-- Everything that decides something is in llembas.core (pure, tested);
-- this file is the part that talks to the terminal.

local wezterm = require 'wezterm'
local core = require 'llembas.core'

local M = {}
M.core = core

local act = wezterm.action
local opts = core.defaults()
local registered = false

-- Events of the layer. A key or a palette entry emits one of these.
local EV = {
  ask = 'llembas-ask',
  ask_screen = 'llembas-ask-screen',
  ask_line = 'llembas-ask-line',
  ask_screen_line = 'llembas-ask-screen-line',
  new_session = 'llembas-new-session',
  resume = 'llembas-resume',
  resume_pick = 'llembas-resume-pick',
  toggle_display = 'llembas-toggle-display',
  private = 'llembas-private',
  login = 'llembas-login',
  ide = 'llembas-ide',
  setup = 'llembas-setup',
  dismiss = 'llembas-dismiss',
}
M.events = EV

----------------------------------------------------------------------------
-- State that outlives a configuration reload. wezterm.GLOBAL holds only
-- strings, numbers, booleans and tables with string keys.

local function global(section)
  local name = 'llembas_' .. section
  if wezterm.GLOBAL[name] == nil then
    wezterm.GLOBAL[name] = {}
  end
  return wezterm.GLOBAL[name]
end

local function pane_key(pane_id)
  return 'p' .. tostring(pane_id)
end

function M.is_private(pane_id)
  return global('private')[pane_key(pane_id)] == true
end

local function set_private(pane_id, on)
  global('private')[pane_key(pane_id)] = on and true or false
end

----------------------------------------------------------------------------
-- Talking to the person

local function is_windows()
  return wezterm.target_triple:find('windows', 1, true) ~= nil
end

-- A message in the terminal itself: an overlay with one line to dismiss it.
local function tell(window, pane, message)
  wezterm.log_warn('LLeMbas: ' .. message:gsub('\r\n', ' '))
  window:perform_action(
    act.InputSelector {
      title = 'LLeMbas',
      description = message .. '\r\n',
      choices = { { label = 'OK', id = 'ok' } },
      action = act.EmitEvent(EV.dismiss),
    },
    pane
  )
end

----------------------------------------------------------------------------
-- The LLeMbas CLI

local function file_exists(path)
  local f = io.open(path, 'r')
  if f then
    f:close()
    return true
  end
  return false
end

-- The path of the CLI, or nil. Looks at files only; starts nothing.
local function first_existing(list)
  for _, candidate in ipairs(list) do
    if file_exists(candidate) then
      return candidate
    end
  end
  return nil
end

function M.find_cli()
  return first_existing(core.cli_candidates(opts.cli, wezterm.home_dir, os.getenv 'PATH', is_windows()))
end

-- The path of LLeMbas IDE's launcher, or nil. Files only; starts nothing.
function M.find_ide()
  return first_existing(core.ide_candidates(opts.ide, wezterm.home_dir, os.getenv 'PATH', is_windows()))
end

-- The set-up program shipped beside the terminal's binaries, or nil.
function M.find_setup()
  local dir = wezterm.executable_dir
  if type(dir) ~= 'string' or dir == '' then
    return nil
  end
  local path = dir .. '/' .. core.SETUP_NAME
  return file_exists(path) and path or nil
end

-- The CLI, or nil after telling the person why not.
local function need_cli(window, pane)
  local cli = M.find_cli()
  if cli then
    return cli
  end
  local told = global('told')
  if told.cli_missing then
    tell(window, pane, core.messages.cli_missing_short)
  else
    told.cli_missing = true
    tell(window, pane, core.messages.cli_missing)
  end
  return nil
end

-- Does this CLI know about terminals? Asked once per CLI path, at the first
-- thing that needs it (never at startup). The decision itself is
-- core.cli_supports_terminal.
local function cli_knows_terminals(window, pane, cli)
  local cache = global('cli_version')
  local key = 'v:' .. cli
  local version = cache[key]
  if version == nil then
    local ok, stdout = wezterm.run_child_process { cli, '--version' }
    version = ok and core.one_line(stdout or '', 64) or ''
    cache[key] = version
  end
  local supports = core.cli_supports_terminal(version)
  if supports == false then
    tell(window, pane, string.format(core.messages.cli_too_old, version, core.MIN_CLI_VERSION))
    return false
  end
  return true
end

----------------------------------------------------------------------------
-- Panes

local function pane_session(pane)
  return core.session_from_vars(pane:get_user_vars())
end

local function pane_cwd(pane)
  local ok, value = pcall(function()
    return pane:get_current_working_dir()
  end)
  if ok then
    return core.cwd_from(value)
  end
  return nil
end

-- The LLeMbas pane of the tab that `pane` is in (another pane rather than
-- `pane` itself when there are several), or nil.
local function session_pane_of_tab(pane)
  local tab = pane:tab()
  if not tab then
    return nil
  end
  local by_id = {}
  local list = {}
  for _, p in ipairs(tab:panes()) do
    local id = p:pane_id()
    by_id[id] = p
    list[#list + 1] = { pane_id = id, user_vars = p:get_user_vars() }
  end
  local id = core.find_session_pane(list, pane:pane_id())
  return id and by_id[id] or nil
end

local function is_local(pane)
  local ok, name = pcall(function()
    return pane:get_domain_name()
  end)
  return not ok or name == 'local'
end

-- Start the CLI in a new pane beside `pane`.
local function split_with(pane, args)
  return pane:split {
    direction = opts.split.direction,
    size = opts.split.size,
    args = args,
    cwd = pane_cwd(pane),
  }
end

local function spawn_cli(window, pane, args)
  if opts.new_session_in == 'tab' then
    window:perform_action(act.SpawnCommandInNewTab { args = args, cwd = pane_cwd(pane) }, pane)
    return nil
  end
  return split_with(pane, args)
end

-- Text for a session that is still starting: it is sent when the pane first
-- says that it is idle (user-var-changed, below), and dropped after a minute.
local PENDING_SECONDS = 60

local function send_when_ready(pane, kind, text)
  local key = pane_key(pane:pane_id())
  global('pending_kind')[key] = kind
  global('pending_at')[key] = os.time()
  global('pending_text')[key] = text
end

local function send_question(pane, question, context_path)
  pane:send_text(core.ask_bytes(question, context_path))
end

local function deliver_pending(pane)
  local key = pane_key(pane:pane_id())
  local texts = global('pending_text')
  local text = texts[key]
  if type(text) ~= 'string' or text == '' then
    return
  end
  texts[key] = ''
  local at = global('pending_at')[key]
  if type(at) ~= 'number' or os.time() - at > PENDING_SECONDS then
    return
  end
  if global('pending_kind')[key] == 'question' then
    send_question(pane, text)
  else
    pane:send_text(text .. '\r')
  end
end

----------------------------------------------------------------------------
-- Terminal context

-- The directory the context files live in: the terminal's own runtime
-- directory (where its socket is), which only the person can read.
local function runtime_dir()
  local sock = os.getenv 'LLEMBAS_TTY_UNIX_SOCKET'
  if sock and sock ~= '' then
    local dir = sock:match('^(.*)[/\\][^/\\]+$')
    if dir and dir ~= '' then
      return dir
    end
  end
  local xdg = os.getenv 'XDG_RUNTIME_DIR'
  if xdg and xdg ~= '' then
    return xdg .. '/llembas-tty'
  end
  return wezterm.home_dir .. '/.local/share/llembas-tty'
end

local function random_hex()
  local f = io.open('/dev/urandom', 'rb')
  if f then
    local bytes = f:read(16)
    f:close()
    if bytes and #bytes == 16 then
      return core.hex(bytes)
    end
  end
  local parts = {}
  for i = 1, 4 do
    parts[i] = string.format('%08x', math.random(0, 0x7fffffff))
  end
  return table.concat(parts)
end

local function sweep(dir, now)
  local ok, entries = pcall(wezterm.read_dir, dir)
  if not ok or type(entries) ~= 'table' then
    return
  end
  for _, path in ipairs(entries) do
    if core.is_stale_context_file(path, now) then
      os.remove(path)
    end
  end
end

-- What the pane shows, as the table of the context file; or nil and why not.
--   explicit_screen: the person asked about the screen itself, so the visible
--   screen is taken even from a full-screen program.
function M.gather_context(pane, explicit_screen)
  if not opts.context.enabled then
    return nil, 'off'
  end
  if M.is_private(pane:pane_id()) then
    return nil, 'private'
  end
  local meta = pane:get_metadata() or {}
  if meta.password_input then
    return nil, 'password'
  end

  local limits = opts.context
  local alt = pane:is_alt_screen_active()
  local blocks = core.array {}
  local screen

  -- Asked about the screen: the screen alone. Otherwise the command blocks,
  -- and the screen only when the shell marks none. A full-screen program
  -- (the alternate screen) gives nothing unless asked.
  local want_screen
  if alt then
    want_screen = explicit_screen or limits.alt_screen
  elseif explicit_screen then
    want_screen = true
  else
    blocks = core.blocks_from_zones(pane:get_semantic_zones(), function(zone)
      return pane:get_text_from_semantic_zone(zone)
    end, limits)
    want_screen = #blocks == 0
  end
  if want_screen then
    screen = core.tail(core.clean(pane:get_lines_as_text(), true), limits.screen_lines, limits.output_bytes)
  end

  local shell
  local ok, program = pcall(function()
    return pane:get_foreground_process_name()
  end)
  if ok then
    shell = core.shell_name(program)
  end

  return core.context {
    pane = pane:pane_id(),
    cwd = pane_cwd(pane),
    shell = shell,
    blocks = blocks,
    screen = screen,
  }
end

-- Write a context to a new file that only the person can read.
-- Returns its path, or nil and why not.
local function write_context(ctx)
  local dir = runtime_dir()
  local now = os.time()
  sweep(dir, now)
  local json = core.encode_context(ctx)
  local sep = is_windows() and '\\' or '/'
  local path = dir .. sep .. core.context_file_name(now, random_hex())

  -- Made empty first and closed to everybody else before anything is written.
  local f, err = io.open(path, 'w')
  if not f then
    return nil, tostring(err)
  end
  f:close()
  if not is_windows() then
    local ok = wezterm.run_child_process { 'chmod', '600', path }
    if not ok then
      os.remove(path)
      return nil, 'chmod failed'
    end
  end
  f, err = io.open(path, 'w')
  if not f then
    os.remove(path)
    return nil, tostring(err)
  end
  f:write(json)
  f:close()
  return path
end

----------------------------------------------------------------------------
-- Ask the model

local function ask(window, pane, line, explicit_screen)
  local question = core.question_text(line or '')
  if question == '' then
    return
  end
  local cli = need_cli(window, pane)
  if not cli then
    return
  end
  if not is_local(pane) then
    tell(window, pane, core.messages.remote)
    return
  end
  if not cli_knows_terminals(window, pane, cli) then
    return
  end

  -- Asked from inside the LLeMbas pane: it is simply typed there.
  if pane_session(pane) then
    send_question(pane, question)
    return
  end

  local path
  local ctx, why = M.gather_context(pane, explicit_screen)
  if ctx then
    local err
    path, err = write_context(ctx)
    if not path then
      tell(window, pane, string.format(core.messages.write_failed, core.one_line(err or '', 120)))
    end
  elseif why == 'private' then
    tell(window, pane, core.messages.private)
  elseif why == 'password' then
    tell(window, pane, core.messages.password)
  end

  local target = session_pane_of_tab(pane)
  if target then
    send_question(target, question, path)
    return
  end

  local args = { cli }
  if path then
    args[#args + 1] = '--terminal-context'
    args[#args + 1] = path
  end
  local new_pane = split_with(pane, args)
  if new_pane then
    send_when_ready(new_pane, 'question', question)
  end
end

local function prompt_for(event, description)
  return function(window, pane)
    window:perform_action(
      act.PromptInputLine {
        description = description,
        prompt = 'ask> ',
        action = act.EmitEvent(event),
      },
      pane
    )
  end
end

----------------------------------------------------------------------------
-- Sessions

local function new_session(window, pane)
  local cli = need_cli(window, pane)
  if cli then
    spawn_cli(window, pane, { cli })
  end
end

local function login(window, pane)
  local cli = need_cli(window, pane)
  if cli then
    split_with(pane, { cli, 'login' })
  end
end

-- Install what is missing of the family (the CLI, LLeMbas IDE), each as its own installation:
-- the set-up program runs in a pane, says what it would do, and asks before each step.
local function setup(window, pane)
  local program = M.find_setup()
  if not program then
    tell(window, pane, core.messages.setup_missing)
    return
  end
  split_with(pane, { program })
end

-- LLeMbas IDE in a new tab, in the pane's directory.
local function open_ide(window, pane)
  local ide = M.find_ide()
  if not ide then
    tell(window, pane, core.messages.ide_missing)
    return
  end
  window:perform_action(act.SpawnCommandInNewTab { args = { ide }, cwd = pane_cwd(pane) }, pane)
end

local function resume(window, pane)
  local cli = need_cli(window, pane)
  if not cli then
    return
  end
  local choices
  local ok, stdout = wezterm.run_child_process { cli, 'sessions', '--json' }
  if ok and type(stdout) == 'string' then
    local decode = wezterm.serde and wezterm.serde.json_decode or wezterm.json_parse
    local parsed, decoded = pcall(decode, stdout)
    if parsed then
      choices = core.session_choices(decoded)
    end
  end
  if choices then
    window:perform_action(
      act.InputSelector {
        title = 'LLeMbas: resume a session',
        choices = choices,
        fuzzy = true,
        action = act.EmitEvent(EV.resume_pick),
      },
      pane
    )
    return
  end
  -- A CLI with no list for programs: its own session list, in a new pane.
  local new_pane = split_with(pane, { cli })
  if new_pane then
    send_when_ready(new_pane, 'command', '/sessions')
  end
end

local function resume_pick(window, pane, id)
  if not core.is_session_id(id) then
    return
  end
  local cli = need_cli(window, pane)
  if cli then
    spawn_cli(window, pane, { cli, '-s', id })
  end
end

local function toggle_display(window, pane)
  local target = pane_session(pane) and pane or session_pane_of_tab(pane)
  if not target then
    tell(window, pane, core.messages.no_session_pane)
    return
  end
  window:perform_action(act.SendKey { key = 'd', mods = 'ALT' }, target)
end

local function toggle_private(window, pane)
  local id = pane:pane_id()
  local on = not M.is_private(id)
  set_private(id, on)
  if not opts.session_bar then
    tell(window, pane, on and core.messages.private_on or core.messages.private_off)
  end
end

----------------------------------------------------------------------------
-- The session bar and the tab mark

local function update_status(window, pane)
  local shown = global('bar')
  local key = 'w' .. tostring(window:window_id())
  local items = core.bar_items(pane_session(pane), opts.bar.fields, M.is_private(pane:pane_id()))
  if items then
    window:set_right_status(wezterm.format(items))
    shown[key] = true
  elseif shown[key] then
    -- only what the layer itself put there is ever cleared
    window:set_right_status ''
    shown[key] = false
  end
end

local function format_tab_title(tab, _, _, config, _, max_width)
  local show_index, zero_based = true, false
  pcall(function()
    show_index = config.show_tab_index_in_tab_bar
    zero_based = config.tab_and_split_indices_are_zero_based
  end)
  return core.tab_title(tab, { max_width = max_width, show_index = show_index, zero_based = zero_based })
end

local PALETTE = {
  { 'LLeMbas: ask the model', 'ask', 'md_comment_question_outline' },
  { 'LLeMbas: ask about this screen', 'ask_screen', 'md_monitor_eye' },
  { 'LLeMbas: new session here', 'new_session', 'md_plus_box_outline' },
  { 'LLeMbas: resume a session', 'resume', 'md_history' },
  { 'LLeMbas: toggle side display', 'toggle_display', 'md_dock_right' },
  { 'LLeMbas: private pane on/off', 'private', 'md_eye_off_outline' },
  { 'LLeMbas: log in', 'login', 'md_login' },
  { 'LLeMbas: open LLeMbas IDE here', 'ide', 'md_code_braces' },
  { 'LLeMbas: set up (CLI and IDE)', 'setup', 'md_download' },
}

local function palette()
  local entries = {}
  for i, e in ipairs(PALETTE) do
    entries[i] = { brief = e[1], action = act.EmitEvent(EV[e[2]]), icon = e[3] }
  end
  return entries
end

----------------------------------------------------------------------------

local function register_events()
  if registered then
    return
  end
  registered = true

  wezterm.on(EV.ask, prompt_for(EV.ask_line, 'Ask LLeMbas. It is given the last commands of this pane and their output.'))
  wezterm.on(EV.ask_screen, prompt_for(EV.ask_screen_line, 'Ask LLeMbas about what is on this screen.'))
  wezterm.on(EV.ask_line, function(window, pane, line)
    ask(window, pane, line, false)
  end)
  wezterm.on(EV.ask_screen_line, function(window, pane, line)
    ask(window, pane, line, true)
  end)
  wezterm.on(EV.new_session, new_session)
  wezterm.on(EV.resume, resume)
  wezterm.on(EV.resume_pick, resume_pick)
  wezterm.on(EV.toggle_display, toggle_display)
  wezterm.on(EV.private, toggle_private)
  wezterm.on(EV.login, login)
  wezterm.on(EV.ide, open_ide)
  wezterm.on(EV.setup, setup)
  wezterm.on(EV.dismiss, function() end)

  wezterm.on('user-var-changed', function(_, pane, name, value)
    if name == 'lembas_state' and value == 'idle' then
      deliver_pending(pane)
    end
  end)

  if opts.session_bar then
    wezterm.on('update-status', update_status)
  end
  if opts.tab_marker then
    wezterm.on('format-tab-title', format_tab_title)
  end
  if opts.palette then
    wezterm.on('augment-command-palette', palette)
  end
end

local KEY_EVENTS = {
  ask = EV.ask,
  new_session = EV.new_session,
  resume = EV.resume,
  toggle_display = EV.toggle_display,
  private = EV.private,
  ide = EV.ide,
}

-- apply(config, options): add the layer to a configuration. Returns config.
function M.apply(config, options)
  local warnings
  opts, warnings = core.options(options)
  for _, w in ipairs(warnings) do
    wezterm.log_warn('llembas: ' .. w)
  end
  M.options = opts
  if not opts.enabled then
    return config
  end

  local keys = config.keys or {}
  for _, name in ipairs { 'ask', 'new_session', 'resume', 'toggle_display', 'private', 'ide' } do
    local k = opts.keys[name]
    if k then
      keys[#keys + 1] = { key = k.key, mods = k.mods, action = act.EmitEvent(KEY_EVENTS[name]) }
    end
  end
  config.keys = keys

  if opts.autocomplete then
    -- The shipped shell integration completes the prompt only when it sees this.
    local env = config.set_environment_variables or {}
    env.LLEMBAS_TTY_AUTOCOMPLETE = '1'
    local cli = M.find_cli()
    if cli then
      env.LLEMBAS_TTY_CLI = cli
    end
    config.set_environment_variables = env
  end

  register_events()
  return config
end

return M
