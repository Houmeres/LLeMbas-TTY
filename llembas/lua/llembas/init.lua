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
-- With AI switched off (the `ai` option, and a key at any moment) every key
-- of the layer but the switch does nothing.
--
-- LLeMbas itself is the LLeMbas CLI, the engine behind the terminal. The
-- person asks at their own prompt (the ask line, drawn by the terminal in
-- place of the shell's line); the answer shows in the display, a pane on the
-- right that the layer starts (`lembas terminal`); what the agent does in a
-- shell is typed into the person's own pane. The CLI's own interface is
-- opened whole, in a tab, by a key - never in a split.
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
  cli = 'llembas-cli',
  ai = 'llembas-ai',
  approve = 'llembas-approve',
  always = 'llembas-always',
  deny = 'llembas-deny',
  stop = 'llembas-stop',
  new = 'llembas-new',
  display = 'llembas-display',
  model = 'llembas-model',
  model_pick = 'llembas-model-pick',
  ac_model = 'llembas-autocomplete-model',
  ac_model_pick = 'llembas-autocomplete-model-pick',
  mode = 'llembas-mode',
  mode_pick = 'llembas-mode-pick',
  private = 'llembas-private',
  suggestions = 'llembas-suggestions',
  highlight = 'llembas-highlight',
  autocomplete = 'llembas-autocomplete',
  clear_history = 'llembas-clear-history',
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

-- A switch: what the person last set it to, else what the options say.
local SWITCHES = { ai = true, suggestions = true, highlight = true, autocomplete = true }

function M.is_on(name)
  local set = global('switch')[name]
  if set ~= nil then
    return set == true
  end
  return opts[name] == true
end

-- The part of the terminal itself that draws on a pane (the ask line, the
-- suggestion, the colours of the command line): `wezterm.llembas`, there in
-- the window's own program and nowhere else. nil elsewhere, and in the tests.
local function native()
  local n = wezterm.llembas
  if type(n) == 'table' then
    return n
  end
  return nil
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

-- A word in passing, which must not take the keyboard: drawn for a moment at
-- the cursor's row by the terminal itself; where that part is missing, the
-- overlay after all.
local function say(window, pane, message)
  local n = native()
  if n and n.notice then
    local ok = pcall(n.notice, pane, core.one_line(message, 200))
    if ok then
      return
    end
  end
  tell(window, pane, message)
end

-- How a key of the layer reads to the person: "Ctrl+Shift+A", or the palette's name.
local function key_name(name, palette_name)
  local k = opts.keys[name]
  if type(k) == 'table' then
    local mods = k.mods ~= 'NONE' and (k.mods:gsub('|', '+'):gsub('CTRL', 'Ctrl'):gsub('SHIFT', 'Shift'):gsub('ALT', 'Alt') .. '+') or ''
    return mods .. k.key
  end
  return '"' .. palette_name .. '" in the command palette'
end

-- Tell the terminal's own part what is on. Called when the layer is applied
-- and whenever a switch moves.
local function push_native()
  local n = native()
  if not (n and n.configure) then
    return
  end
  local ai = M.is_on 'ai'
  pcall(n.configure, {
    suggestions = M.is_on 'suggestions',
    highlight = M.is_on 'highlight',
    -- the AI's suggestion only with AI on: nothing leaves the machine with it off
    ai_complete = ai and M.is_on 'autocomplete',
    cli = M.find_cli() or '',
    history = opts.history.enabled,
    history_max = opts.history.max,
    colors = opts.colors,
  })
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

local function first_existing(list)
  for _, candidate in ipairs(list) do
    if file_exists(candidate) then
      return candidate
    end
  end
  return nil
end

-- The path of the CLI, or nil. Looks at files only; starts nothing.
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

-- AI on? When it is off the person is told once, and then the keys are quiet.
local function ai_on(window, pane)
  if M.is_on 'ai' then
    return true
  end
  local told = global('told')
  if not told.ai_off then
    told.ai_off = true
    tell(window, pane, string.format(core.messages.ai_off, key_name('ai', 'LLeMbas: AI on/off')))
  end
  return false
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

local function json_decode(text)
  local decode = wezterm.serde and wezterm.serde.json_decode or wezterm.json_parse
  local ok, decoded = pcall(decode, text)
  if ok then
    return decoded
  end
  return nil
end

-- What this CLI says of itself, asked once per CLI path at the first thing
-- that needs it (never at startup): core.cli_info's table, or false for a CLI
-- that does not say (then `version` is what `--version` printed).
local function cli_info(cli)
  local cache = global('cli_info')
  local key = 'c:' .. cli
  local cached = cache[key]
  if cached == nil then
    local info
    local ok, stdout = wezterm.run_child_process(core.version_json_args(cli))
    if ok and type(stdout) == 'string' then
      info = core.cli_info(json_decode(stdout))
    end
    if info then
      cached = { known = true, version = info.version, contract = info.contract, has = info.has }
    else
      local ok2, plain = wezterm.run_child_process { cli, '--version' }
      cached = { known = false, version = ok2 and core.one_line(plain or '', 64) or '' }
    end
    cache[key] = cached
    cached = cache[key]
  end
  if cached.known then
    return { version = cached.version, contract = cached.contract, has = cached.has }, cached.version
  end
  return false, cached.version
end

-- Can this CLI be the terminal's display? Said in words when it cannot: there
-- is no falling back to the CLI's own interface in a split.
local function cli_has_display(window, pane, cli)
  local info, version = cli_info(cli)
  if info and core.cli_has(info, 'display') then
    return true
  end
  if not info and core.cli_supports_terminal(version) == false then
    tell(window, pane, string.format(core.messages.cli_too_old, version, core.MIN_CLI_VERSION))
    return false
  end
  tell(
    window,
    pane,
    string.format(core.messages.display_missing, version ~= '' and version or '?', key_name('cli', 'LLeMbas: open the CLI'))
  )
  return false
end

-- The terminal's two models as the CLI keeps them (core.terminal_models), or
-- nil. Asked once and kept; asked again after a choice.
local function terminal_models(cli, refresh)
  local cache = global('models')
  if cache.asked and not refresh then
    return cache.known and cache or nil
  end
  cache.asked = true
  cache.known = false
  local info = cli_info(cli)
  if not (info and core.cli_has(info, 'models')) then
    return nil
  end
  local ok, stdout = wezterm.run_child_process(core.models_args(cli))
  local models = ok and type(stdout) == 'string' and core.terminal_models(json_decode(stdout)) or nil
  if not models then
    return nil
  end
  cache.known = true
  cache.main = models.main or ''
  cache.autocomplete = models.autocomplete or ''
  cache.choices = models.choices
  return cache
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

local function tab_key(tab)
  local ok, id = pcall(function()
    return tab:tab_id()
  end)
  return ok and type(id) == 'number' and id or 0
end

-- The display of the tab that `pane` is in: the pane, and its session (nil
-- while it is still starting). nil when the tab has none.
local function display_of(pane)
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
  local id = core.find_display_pane(list, global('display')['t' .. tostring(tab_key(tab))])
  if id == nil then
    return nil
  end
  return by_id[id], pane_session(by_id[id])
end

local sweep_status

local function is_local(pane)
  local ok, name = pcall(function()
    return pane:get_domain_name()
  end)
  return not ok or name == 'local'
end

-- Where the panes' status records of this run of the terminal are.
local function status_dir()
  local explicit = os.getenv 'LLEMBAS_TTY_STATUS_DIR'
  if type(explicit) == 'string' and explicit:sub(1, 1) == '/' then
    return explicit
  end
  local base = core.status_dir(os.getenv, wezterm.home_dir)
  local pid
  pcall(function()
    pid = wezterm.procinfo.pid()
  end)
  return core.status_dir_of(base, pid)
end

-- Records of terminals that are gone: their directories are removed (the
-- records in them, then the directory), when a display is about to start.
sweep_status = function()
  local base = core.status_dir(os.getenv, wezterm.home_dir)
  if not base or is_windows() then
    return
  end
  local ok, entries = pcall(wezterm.read_dir, base)
  if not ok or type(entries) ~= 'table' then
    return
  end
  for _, dir in ipairs(entries) do
    local pid = core.status_dir_pid(dir)
    if pid then
      local alive = io.open(string.format('/proc/%d/stat', pid), 'r')
      if alive then
        alive:close()
      elseif io.open('/proc/self/stat', 'r') then
        local ok2, files = pcall(wezterm.read_dir, dir)
        for _, f in ipairs(ok2 and type(files) == 'table' and files or {}) do
          if (f:match('([^/]+)$') or ''):match('^pane%-%d+%.status') then
            os.remove(f)
          end
        end
        os.remove(dir)
      end
    end
  end
end

-- The mode a display is started in: what the person last chose, else the option.
local function wanted_mode()
  local chosen = global('choice').mode
  if core.MODES[chosen] then
    return chosen
  end
  return opts.mode
end

-- Start the display to the right of `pane`. The focus stays where it was.
local function start_display(pane, cli, context_path)
  local tab = pane:tab()
  local id = tab and tab_key(tab) or 0
  local seeds = global('choice')
  if type(seeds.seed) ~= 'number' then
    seeds.seed = os.time()
  end
  local fresh = global('fresh')
  local args = core.display_args(cli, {
    window = core.window_id(seeds.seed, id),
    pane = pane:pane_id(),
    context = context_path,
    mode = wanted_mode(),
    new = fresh['t' .. tostring(id)] == true,
  })
  fresh['t' .. tostring(id)] = false
  sweep_status()
  local display = pane:split {
    direction = 'Right',
    size = opts.display.width,
    args = is_windows() and args or core.held(args),
    cwd = pane_cwd(pane),
  }
  if display then
    global('display')['t' .. tostring(id)] = display:pane_id()
    -- the person goes on typing in their own pane
    pcall(function()
      pane:activate()
    end)
  end
  return display
end

-- A question for a display that is still starting: it is sent when the pane
-- first says that it is idle (user-var-changed, below), and dropped after a
-- minute.
local PENDING_SECONDS = 60

local function send_when_ready(pane, text)
  local key = pane_key(pane:pane_id())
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
  send_question(pane, text)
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

-- Write text to a new file that only the person can read: made empty and
-- closed to everybody else before anything is written. Returns true, or nil
-- and why not.
local function write_private(path, text)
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
  f:write(text)
  f:close()
  return true
end

-- Write a context to a new file. Returns its path, or nil and why not.
local function write_context(ctx)
  local dir = runtime_dir()
  local now = os.time()
  sweep(dir, now)
  local json = core.encode_context(ctx)
  local sep = is_windows() and '\\' or '/'
  local path = dir .. sep .. core.context_file_name(now, random_hex())
  local ok, err = write_private(path, json)
  if not ok then
    return nil, err
  end
  return path
end

----------------------------------------------------------------------------
-- Ask the model

local function ask(window, pane, line, explicit_screen)
  local question = core.question_text(line or '')
  if question == '' then
    return
  end
  if not ai_on(window, pane) then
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

  -- Asked from inside a pane that runs LLeMbas itself (the CLI opened whole,
  -- or the display): it is simply typed there.
  if pane_session(pane) then
    send_question(pane, question)
    return
  end

  if not cli_has_display(window, pane, cli) then
    return
  end

  local display, session = display_of(pane)
  if session and session.state == 'asking' then
    say(
      window,
      pane,
      string.format(core.messages.answer_first, key_name('approve', 'LLeMbas: approve'), key_name('deny', 'LLeMbas: deny'))
    )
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

  if display then
    -- hidden behind a zoomed pane: shown again, the answer is about to come
    window:perform_action(act.SetPaneZoomState(false), pane)
    if session then
      -- idle: a new turn. In a turn: words added to it, as the display takes them.
      send_question(display, question, path)
    else
      -- still starting: only the newest question waits for it
      send_when_ready(display, question)
    end
    return
  end

  local new_display = start_display(pane, cli, path)
  if new_display then
    send_when_ready(new_display, question)
  end
end

-- The model and mode a question would be answered with, for the ask line.
local function ask_prefix(pane, screen)
  local model, mode
  local _, session = display_of(pane)
  if session then
    model, mode = session.model, session.mode
  end
  if not model then
    local cli = M.find_cli()
    local models = cli and terminal_models(cli) or nil
    model = models and models.main ~= '' and models.main or nil
  end
  return core.ask_prefix(model, mode or wanted_mode(), screen)
end

-- The ask key: the terminal turns the line the person is on into the ask
-- line, in its place. Without that part of the terminal (not in the window's
-- program), a one-line prompt.
local function ask_key(event, description, screen)
  return function(window, pane)
    if not ai_on(window, pane) then
      return
    end
    local n = native()
    if n and n.ask_line then
      local ok = pcall(n.ask_line, window, pane, { prefix = ask_prefix(pane, screen), event = event })
      if ok then
        return
      end
    end
    window:perform_action(
      act.PromptInputLine {
        description = description,
        prompt = ask_prefix(pane, screen) .. ' › ',
        action = act.EmitEvent(event),
      },
      pane
    )
  end
end

----------------------------------------------------------------------------
-- The display, from the person's own pane

-- The display and its session when one runs in this tab; nil after a word
-- to the person when none does.
local function need_display(window, pane)
  local display, session = display_of(pane)
  if display and session then
    return display, session
  end
  say(window, pane, core.messages.no_display)
  return nil
end

local function answer(which)
  return function(window, pane)
    if not ai_on(window, pane) then
      return
    end
    local display, session = need_display(window, pane)
    if not display then
      return
    end
    if session.state ~= 'asking' then
      say(window, pane, core.messages.nothing_waits)
      return
    end
    display:send_text(core.DISPLAY_KEYS[which])
  end
end

local function stop(window, pane)
  if not ai_on(window, pane) then
    return
  end
  local display = need_display(window, pane)
  if display then
    display:send_text(core.DISPLAY_KEYS.stop)
  end
end

local function new_conversation(window, pane)
  if not ai_on(window, pane) then
    return
  end
  local display, session = display_of(pane)
  if display and session then
    if session.state ~= 'idle' then
      say(window, pane, core.messages.busy)
      return
    end
    display:send_text(core.display_line 'new')
    return
  end
  local tab = pane:tab()
  global('fresh')['t' .. tostring(tab and tab_key(tab) or 0)] = true
  say(window, pane, core.messages.new_next)
end

-- Show or hide the display. Hidden, it runs on behind the person's pane
-- (which is zoomed over it); with none yet, one is started.
local function toggle_display(window, pane)
  if not ai_on(window, pane) then
    return
  end
  local display = display_of(pane)
  if display then
    if display:pane_id() == pane:pane_id() then
      -- from inside the display: back to the pane beside it
      window:perform_action(act.ActivatePaneDirection 'Left', pane)
      return
    end
    window:perform_action(act.TogglePaneZoomState, pane)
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
  if cli_has_display(window, pane, cli) then
    start_display(pane, cli, nil)
  end
end

local function choose_model(which, pick_event, title)
  return function(window, pane)
    if not ai_on(window, pane) then
      return
    end
    local cli = need_cli(window, pane)
    if not cli then
      return
    end
    local info, version = cli_info(cli)
    if not (info and core.cli_has(info, 'models')) then
      tell(window, pane, string.format(core.messages.models_missing, version ~= '' and version or '?'))
      return
    end
    local models = terminal_models(cli, true)
    local choices = models and models.choices and models.choices[which]
    if not choices or #choices == 0 then
      tell(window, pane, core.messages.models_failed)
      return
    end
    local list = {}
    for i, c in ipairs(choices) do
      list[i] = { id = c.id, label = c.label }
    end
    window:perform_action(
      act.InputSelector { title = title, choices = list, fuzzy = true, action = act.EmitEvent(pick_event) },
      pane
    )
  end
end

local function model_picked(which)
  return function(window, pane, id)
    if not core.is_model_ref(id) or not M.is_on 'ai' then
      return
    end
    local cli = need_cli(window, pane)
    if not cli then
      return
    end
    wezterm.run_child_process(core.models_set_args(cli, which, id))
    terminal_models(cli, true)
    if which == 'main' then
      local display, session = display_of(pane)
      if display and session then
        if session.state == 'idle' then
          display:send_text(core.display_line('model', id))
        else
          say(window, pane, core.messages.busy)
          return
        end
      end
    end
    say(window, pane, string.format(core.messages.model_set, id))
  end
end

local function choose_mode(window, pane)
  if not ai_on(window, pane) then
    return
  end
  window:perform_action(
    act.InputSelector {
      title = 'LLeMbas: mode',
      choices = {
        { id = 'manual', label = 'manual  ·  every command is asked before it is typed' },
        { id = 'auto', label = 'auto  ·  commands the rules allow are typed without asking' },
      },
      action = act.EmitEvent(EV.mode_pick),
    },
    pane
  )
end

local function mode_picked(window, pane, id)
  if not core.MODES[id] then
    return
  end
  global('choice').mode = id
  local display, session = display_of(pane)
  if display and session then
    display:send_text(core.display_line('mode', id))
  end
  say(window, pane, string.format(core.messages.mode_set, id))
end

----------------------------------------------------------------------------
-- The CLI whole, log in, set-up, the IDE

-- The CLI itself, as if `lembas` were typed: a new tab, all of it, in the
-- pane's directory.
local function open_cli(window, pane)
  if not ai_on(window, pane) then
    return
  end
  local cli = need_cli(window, pane)
  if cli then
    window:perform_action(act.SpawnCommandInNewTab { args = { cli }, cwd = pane_cwd(pane) }, pane)
  end
end

local function login(window, pane)
  if not ai_on(window, pane) then
    return
  end
  local cli = need_cli(window, pane)
  if cli then
    window:perform_action(act.SpawnCommandInNewTab { args = { cli, 'login' }, cwd = pane_cwd(pane) }, pane)
  end
end

-- Install what is missing of the family (the CLI, LLeMbas IDE), each as its own installation:
-- the set-up program runs in a tab, says what it would do, and asks before each step.
local function setup(window, pane)
  local program = M.find_setup()
  if not program then
    tell(window, pane, core.messages.setup_missing)
    return
  end
  window:perform_action(act.SpawnCommandInNewTab { args = { program }, cwd = pane_cwd(pane) }, pane)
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

----------------------------------------------------------------------------
-- Switches

local SWITCH_NAMES = {
  ai = 'AI',
  suggestions = 'suggestions',
  highlight = 'syntax highlighting',
  autocomplete = 'AI autocomplete',
}

local function switch(name)
  return function(window, pane)
    local on = not M.is_on(name)
    global('switch')[name] = on
    push_native()
    local n = native()
    if name ~= 'ai' and not (n and n.configure) then
      tell(window, pane, core.messages.needs_terminal)
      return
    end
    say(window, pane, string.format(core.messages.switched, SWITCH_NAMES[name], on and 'on' or 'off'))
  end
end

local function toggle_private(window, pane)
  local id = pane:pane_id()
  local on = not M.is_private(id)
  global('private')[pane_key(id)] = on
  local n = native()
  if n and n.set_private then
    pcall(n.set_private, id, on)
  end
  if not opts.session_bar or (n and n.notice) then
    say(window, pane, on and core.messages.private_on or core.messages.private_off)
  end
end

local function clear_history(window, pane)
  local n = native()
  if n and n.clear_history then
    pcall(n.clear_history)
    say(window, pane, core.messages.history_cleared)
  else
    tell(window, pane, core.messages.needs_terminal)
  end
end

----------------------------------------------------------------------------
-- The pane's status record (the shell integration's, by user variable)

-- Keep the pane's status file as the record says, when the shell could not
-- write it itself (a shell on another machine). Only with AI on: its one
-- reader is LLeMbas.
local function store_status(pane, rec)
  local dir = status_dir()
  if not dir then
    return
  end
  local path = dir .. '/' .. core.status_file_name(pane:pane_id())
  local f = io.open(path, 'r')
  if f then
    local have = core.parse_status(f:read(core.LIMITS.status_bytes) or '')
    f:close()
    if core.same_status(have, rec) then
      return -- the shell wrote it
    end
  end
  local tmp = path .. '.tty'
  local text = core.status_text(rec)
  local written = write_private(tmp, text)
  if not written and not is_windows() then
    -- no shell of this machine has made the directory yet
    wezterm.run_child_process { 'mkdir', '-p', '-m', '700', dir }
    written = write_private(tmp, text)
  end
  if written and not os.rename(tmp, path) then
    os.remove(tmp)
  end
end

local function status_changed(pane, value)
  local rec = core.parse_status(value)
  if not rec then
    return
  end
  if M.is_on 'ai' and is_local(pane) then
    store_status(pane, rec)
  end
  -- A command line ran and has ended: the terminal remembers it for its
  -- suggestions (it reads the line from the pane's own screen).
  if rec.state == 'prompt' and rec.ran and opts.history.enabled and not M.is_private(pane:pane_id()) then
    local n = native()
    if n and n.command_ended then
      pcall(n.command_ended, pane, rec.exit or -1, rec.cwd or '')
    end
  end
end

----------------------------------------------------------------------------
-- The session bar and the tab mark

local function update_status(window, pane)
  local shown = global('bar')
  local key = 'w' .. tostring(window:window_id())
  local session = pane_session(pane)
  if not session then
    local _, of_display = display_of(pane)
    session = of_display
  end
  local items = core.bar_items(session, opts.bar.fields, M.is_private(pane:pane_id()), not M.is_on 'ai')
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
  { 'LLeMbas: open the CLI', 'cli', 'md_console' },
  { 'LLeMbas: AI on/off', 'ai', 'md_power' },
  { 'LLeMbas: approve (allow once)', 'approve', 'md_check' },
  { 'LLeMbas: approve always', 'always', 'md_check_all' },
  { 'LLeMbas: deny', 'deny', 'md_close' },
  { 'LLeMbas: stop the turn', 'stop', 'md_stop' },
  { 'LLeMbas: new conversation', 'new', 'md_plus_box_outline' },
  { 'LLeMbas: show/hide the display', 'display', 'md_dock_right' },
  { 'LLeMbas: choose model', 'model', 'md_brain' },
  { 'LLeMbas: choose autocomplete model', 'ac_model', 'md_brain' },
  { 'LLeMbas: choose mode', 'mode', 'md_shield_check_outline' },
  { 'LLeMbas: private pane on/off', 'private', 'md_eye_off_outline' },
  { 'LLeMbas: suggestions on/off', 'suggestions', 'md_format_text' },
  { 'LLeMbas: syntax highlighting on/off', 'highlight', 'md_palette_outline' },
  { 'LLeMbas: AI autocomplete on/off', 'autocomplete', 'md_auto_fix' },
  { 'LLeMbas: clear command history', 'clear_history', 'md_delete_outline' },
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

  wezterm.on(EV.ask, ask_key(EV.ask_line, 'Ask LLeMbas. It is given the last commands of this pane and their output.', false))
  wezterm.on(EV.ask_screen, ask_key(EV.ask_screen_line, 'Ask LLeMbas about what is on this screen.', true))
  wezterm.on(EV.ask_line, function(window, pane, line)
    ask(window, pane, line, false)
  end)
  wezterm.on(EV.ask_screen_line, function(window, pane, line)
    ask(window, pane, line, true)
  end)
  wezterm.on(EV.cli, open_cli)
  wezterm.on(EV.ai, switch 'ai')
  wezterm.on(EV.approve, answer 'approve')
  wezterm.on(EV.always, answer 'always')
  wezterm.on(EV.deny, answer 'deny')
  wezterm.on(EV.stop, stop)
  wezterm.on(EV.new, new_conversation)
  wezterm.on(EV.display, toggle_display)
  wezterm.on(EV.model, choose_model('main', EV.model_pick, 'LLeMbas: model'))
  wezterm.on(EV.model_pick, model_picked 'main')
  wezterm.on(EV.ac_model, choose_model('autocomplete', EV.ac_model_pick, 'LLeMbas: autocomplete model'))
  wezterm.on(EV.ac_model_pick, model_picked 'autocomplete')
  wezterm.on(EV.mode, choose_mode)
  wezterm.on(EV.mode_pick, mode_picked)
  wezterm.on(EV.private, toggle_private)
  wezterm.on(EV.suggestions, switch 'suggestions')
  wezterm.on(EV.highlight, switch 'highlight')
  wezterm.on(EV.autocomplete, switch 'autocomplete')
  wezterm.on(EV.clear_history, clear_history)
  wezterm.on(EV.login, login)
  wezterm.on(EV.ide, open_ide)
  wezterm.on(EV.setup, setup)
  wezterm.on(EV.dismiss, function() end)

  wezterm.on('user-var-changed', function(window, pane, name, value)
    if name == 'lembas_state' and value == 'idle' then
      deliver_pending(pane)
    elseif name == 'lembas_ask' then
      -- The display asks: said where the person is, with the keys that answer.
      local asked = core.parse_ask(value)
      local session = asked and pane_session(pane)
      if asked and session and session.display and M.is_on 'ai' then
        local n = native()
        local at = window:active_pane()
        if n and n.notice and at then
          pcall(
            n.notice,
            at,
            string.format(
              core.messages.asks,
              asked.text,
              key_name('approve', 'LLeMbas: approve'),
              key_name('deny', 'LLeMbas: deny')
            )
          )
        end
      end
    elseif name == core.STATUS_VAR then
      status_changed(pane, value)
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

-- The keys of the layer, in the order they are bound.
local KEYS = {
  'ask',
  'ask_screen',
  'cli',
  'ai',
  'approve',
  'always',
  'deny',
  'stop',
  'new',
  'display',
  'model',
  'mode',
  'private',
  'ide',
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
  for _, name in ipairs(KEYS) do
    local k = opts.keys[name]
    if k then
      keys[#keys + 1] = { key = k.key, mods = k.mods, action = act.EmitEvent(EV[name]) }
    end
  end
  config.keys = keys

  if opts.autocomplete == 'shell' and opts.ai then
    -- The shipped shell integration completes the prompt only when it sees this.
    local env = config.set_environment_variables or {}
    env.LLEMBAS_TTY_AUTOCOMPLETE = '1'
    local cli = M.find_cli()
    if cli then
      env.LLEMBAS_TTY_CLI = cli
    end
    config.set_environment_variables = env
  end

  -- Every pane is told where the status records of this terminal are, so that
  -- the shell integration and LLeMbas agree on it.
  local dir = status_dir()
  if dir then
    local env = config.set_environment_variables or {}
    if env.LLEMBAS_TTY_STATUS_DIR == nil then
      env.LLEMBAS_TTY_STATUS_DIR = dir
    end
    config.set_environment_variables = env
  end

  push_native()
  register_events()
  return config
end

return M
