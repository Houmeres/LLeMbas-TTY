-- LLeMbas TERM: the LLeMbas layer.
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
-- entries. The session bar reads only the variables that LLeMbas set for the
-- terminal (OSC 1337 SetUserVar), never the pane's text.
--
-- The terminal trusts only what it started (core, *THE trust rule*): the
-- display of a tab is the pane this file split and started the engine in,
-- remembered by its id, and nothing is ever written to any other pane - nor
-- to that one once the engine is no longer the program in front of it.
-- Variables a pane sets are shown (sanitised), never obeyed.
-- With AI switched off (the `ai` option, and a key at any moment) no key of
-- the layer reaches the engine, and no process of it is started - but one:
-- pressing the switch itself has the CLI keep that choice (README, *AI on
-- and off*, says exactly what still works).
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
  mode_next = 'llembas-mode-next',
  palette = 'llembas-palette',
  private = 'llembas-private',
  suggestions = 'llembas-suggestions',
  highlight = 'llembas-highlight',
  autocomplete = 'llembas-autocomplete',
  clear_history = 'llembas-clear-history',
  login = 'llembas-login',
  ide = 'llembas-ide',
  setup = 'llembas-setup',
  dismiss = 'llembas-dismiss',
  width = 'llembas-width',
  width_pick = 'llembas-width-pick',
  settings = 'llembas-settings',
  settings_pick = 'llembas-settings-pick',
  ac_status = 'llembas-autocomplete-status',
}
-- What the person can set, and with it say where it holds: each has its
-- event (kept where the directory already has settings of its own, else for
-- the machine) and two more, '-here' and '-everywhere'.
local LEVELS = { here = 'here', everywhere = 'everywhere' }
local LEVELLED = {
  'ai',
  'suggestions',
  'highlight',
  'autocomplete',
  'model',
  'model_pick',
  'ac_model',
  'ac_model_pick',
  'mode',
  'mode_pick',
  'width',
  'width_pick',
}
for _, name in ipairs(LEVELLED) do
  for level in pairs(LEVELS) do
    EV[name .. '_' .. level] = EV[name] .. '-' .. level
  end
end
M.events = EV
-- A key of the layer whose chord LLeMbas IDE has too is bound to its event
-- with this at the end: there it is decided whose the key is (hand_over).
-- The command palette's entries emit the events themselves.
local KEY_SUFFIX = '-key'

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

-- What a setting is when the person never chose: the options (the person's
-- configuration file, else the layer's defaults).
local function option_default(key)
  if key == 'mode' then
    return opts.mode
  elseif key == 'display_width' then
    return opts.display.width
  elseif key == 'main_model' or key == 'autocomplete_model' then
    return nil
  end
  return opts[key] == true
end

-- defined below (Panes); the settings of a pane are those of its directory
local local_cwd

-- The settings of a directory as the engine's store gave them
-- (core.settings_entry): of the pane's own directory when a pane is given,
-- else of the directory followed last (what the terminal's part is told
-- when no pane is in question). nil until they were read, and with a CLI
-- that has no store.
local function settings_entry(pane)
  local cwd
  if pane then
    cwd = local_cwd(pane)
  else
    cwd = global('settings_now').cwd
  end
  if type(cwd) ~= 'string' or cwd == '' then
    return nil
  end
  local e = global('settings_cache')[cwd]
  if e and not e.failed then
    return e
  end
  return nil
end

-- A setting as it applies in `pane` (or, without one, in the directory
-- followed last), and where it comes from:
--   what the person chose in the terminal and the store kept, for this
--   directory ('directory') or for the machine ('global');
--   else, for a directory not read yet, what the store keeps for the
--   machine as far as it was seen ('global');
--   else what they chose in this run of the terminal ('session': AI off,
--   a CLI without a store, or one that refused);
--   else the options ('config').
function M.value(key, pane)
  local e = settings_entry(pane)
  if e then
    local from = e['f_' .. key]
    if from == 'global' or from == 'directory' then
      local v = e['v_' .. key]
      if v ~= nil then
        return v, from, e['p_' .. key]
      end
    end
  end
  local chosen = global('choice')['k_' .. key]
  if chosen ~= nil then
    return chosen, 'session'
  end
  if not e then
    local machine = global('settings_global')['k_' .. key]
    if machine ~= nil then
      return machine, 'global'
    end
  end
  return option_default(key), 'config'
end

function M.is_on(name, pane)
  return M.value(name, pane) == true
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

-- Does the CLI found say its decisions when asked (`lembas complete --debug`,
-- with contract 3)? From what it already said of itself: nothing is started.
function M.engine_explains()
  local cli = M.find_cli()
  local cached = cli and global('cli_info')['c:' .. cli]
  return cached ~= nil and cached.known == true and type(cached.contract) == 'number' and cached.contract >= 3
end

-- Tell the terminal's own part what is on. Called when the layer is applied
-- and whenever a switch moves.
local function push_native()
  local n = native()
  if not (n and n.configure) then
    return
  end
  local ai = M.is_on 'ai'
  local debug = M.engine_explains()
  global('settings_now').debug = debug
  pcall(n.configure, {
    suggestions = M.is_on 'suggestions',
    highlight = M.is_on 'highlight',
    -- the AI's suggestion only with AI on: nothing leaves the machine with it off
    ai_complete = ai and M.is_on 'autocomplete',
    cli = M.find_cli() or '',
    -- the autocomplete model chosen in the terminal; '' leaves it to the engine
    ac_model = M.value 'autocomplete_model' or '',
    ac_timeout_ms = opts.autocomplete_timeout_ms,
    -- an engine of contract 3 says each of its decisions when asked (--debug);
    -- known only once the CLI was asked what it can do, which is never done here
    ac_debug = debug,
    -- the input mark of each pane whose shell reports where it stands: by it
    -- LLeMbas knows that a prompt is empty before it places a command there
    input_mark = ai,
    history = opts.history.enabled,
    history_max = opts.history.max,
    colors = opts.colors,
  })
end

-- Tell the terminal's own part what is on in one pane: the settings of
-- that pane's own directory, which win over what push_native said for
-- every pane. Two windows in two directories each keep their own.
local function push_pane(pane)
  local n = native()
  if not (n and n.configure_pane) or not pane then
    return
  end
  local ai = M.is_on('ai', pane)
  pcall(n.configure_pane, pane:pane_id(), {
    suggestions = M.is_on('suggestions', pane),
    highlight = M.is_on('highlight', pane),
    ai_complete = ai and M.is_on('autocomplete', pane),
    ac_model = M.value('autocomplete_model', pane) or '',
    input_mark = ai,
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
  if M.is_on('ai', pane) then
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

-- How long what a CLI said of itself is taken as it is: after `lembas
-- update` the terminal learns of the new one within this time.
local CLI_INFO_SECONDS = 60

-- What this CLI says of itself, asked at the first thing that needs it
-- (never at startup), and again once it is a minute old: core.cli_info's
-- table, or false for a CLI that does not say (then `version` is what
-- `--version` printed). `recheck`: the answer kept lacks what is needed -
-- ask again now (at most every few seconds), the CLI may have been updated.
local function cli_info(cli, recheck)
  local cache = global('cli_info')
  local key = 'c:' .. cli
  local cached = cache[key]
  if cached ~= nil then
    local age = os.time() - (type(cached.at) == 'number' and cached.at or 0)
    if age >= CLI_INFO_SECONDS or (recheck and age >= 3) then
      cached = nil
    end
  end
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
    cached.at = os.time()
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
  if not (info and core.cli_has(info, 'display')) then
    -- updated since it was asked? (said once to run `lembas update`)
    info, version = cli_info(cli, true)
  end
  if info and core.cli_has(info, 'display') then
    return true
  end
  if core.cli_before_contract(info) then
    -- an engine from before the terminal's new name: it does not know this terminal
    tell(
      window,
      pane,
      string.format(
        core.messages.contract_old,
        version ~= '' and version or '?',
        info.contract,
        core.CONTRACT,
        key_name('cli', 'LLeMbas: open the CLI')
      )
    )
    return false
  end
  if not info then
    tell(window, pane, string.format(core.messages.cli_too_old, version ~= '' and version or '?', key_name('cli', 'LLeMbas: open the CLI')))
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

-- The CLI's path with its links followed, as the system names the program
-- of a running process; nil where the terminal's own part cannot say.
local function real_path(path)
  local n = native()
  if n and n.real_path then
    local ok, real = pcall(n.real_path, path)
    if ok and type(real) == 'string' and real ~= '' then
      return real
    end
  end
  return nil
end

-- Is the program in front of this pane the LLeMbas CLI itself (its own
-- interface, opened whole in a tab)? By the process, never by what the pane
-- says. Only ever a reason to show something or to leave the pane alone.
local function engine_in_front(pane)
  local cli = M.find_cli()
  if not cli then
    return false
  end
  local ok, name = pcall(function()
    return pane:get_foreground_process_name()
  end)
  return ok and core.is_engine(name, cli, real_path(cli))
end

-- How long a display that was seen running is taken to run, where nothing
-- is sent: the bar and the notice are drawn every second, and looking at
-- the processes each time would be work for nothing. Before anything is
-- written to a display it is always looked at anew.
local SEEN_SECONDS = 5
-- A display just started may not have its engine under it yet.
local START_SECONDS = 2

-- A question that waited for a display which then ended before it took it
-- is given back to the person: the ask line opens again with it, and says
-- why (update_status, below). `why` is the last thing the display said.
local function give_back_pending(id, why)
  local key = pane_key(id)
  local text = global('pending_text')[key]
  local at = global('pending_at')[key]
  local path = global('pending_path')[key]
  if type(path) == 'string' and path ~= '' then
    os.remove(path)
  end
  global('pending_text')[key] = nil
  global('pending_at')[key] = nil
  global('pending_path')[key] = nil
  local person = global('display_for')['d' .. tostring(id)]
  if type(text) == 'string' and text ~= '' and type(person) == 'number' and type(at) == 'number' then
    local back = global('give_back')
    back[pane_key(person)] = text
    back[pane_key(person) .. '_why'] = why or ''
    back[pane_key(person) .. '_screen'] = global('pending_screen')[key] == true
  end
  global('pending_screen')[key] = nil
end

local function forget_display(tab_id, id, still_there, why)
  local dkey = 'd' .. tostring(id)
  give_back_pending(id, why)
  -- the context file it was started with, if it never read it
  local ctx = global('display_context')[dkey]
  if type(ctx) == 'string' and ctx ~= '' then
    os.remove(ctx)
  end
  global('display_context')[dkey] = nil
  global('display')['t' .. tostring(tab_id)] = nil
  global('display_args')[dkey] = nil
  global('display_cli')[dkey] = nil
  global('display_real')[dkey] = nil
  global('display_seen')[dkey] = nil
  global('display_started')[dkey] = nil
  -- the pane of a display that ended stays with its last sentence until the
  -- next one starts: then the layer closes it
  global('display_dead')['t' .. tostring(tab_id)] = still_there and id or nil
  local n = native()
  local shown = global('hint')[dkey]
  if n and n.hint and type(shown) == 'string' then
    local old = tonumber(shown:match('^(%d+) '))
    if old then
      pcall(n.hint, old, nil)
    end
  end
  global('hint')[dkey] = nil
end

-- Does the display the layer started in this pane still run there?
-- true, false, or nil when it cannot be known (core.display_runs).
local function display_runs(display)
  local dkey = 'd' .. tostring(display:pane_id())
  local ok, info = pcall(function()
    return display:get_foreground_process_info()
  end)
  local runs = core.display_runs(
    ok and info or nil,
    core.split_args(global('display_args')[dkey]),
    global('display_cli')[dkey],
    global('display_real')[dkey]
  )
  if runs == false then
    local started = global('display_started')[dkey]
    if type(started) == 'number' and os.time() - started <= START_SECONDS then
      return nil -- still starting
    end
  end
  return runs
end

-- The display of the tab that `pane` is in: the pane the layer started
-- there, while it is still in that tab and the engine still runs in it.
-- Returns the pane, its session (what it publishes, for showing; nil while
-- it is starting) and `sure`: true when the engine was seen in front of it
-- at this very call. `now`: look at the processes now (before anything is
-- sent); otherwise a display seen a moment ago is taken as running.
-- nil when the tab has none. A display whose engine is gone is forgotten
-- here: the next question starts a new one.
local function display_of(pane, now)
  local tab = pane:tab()
  if not tab then
    return nil
  end
  local tab_id = tab_key(tab)
  local id = global('display')['t' .. tostring(tab_id)]
  if type(id) ~= 'number' then
    return nil
  end
  local display
  for _, p in ipairs(tab:panes()) do
    if p:pane_id() == id then
      display = p
    end
  end
  if not display then
    forget_display(tab_id, id, false)
    return nil
  end
  local dkey = 'd' .. tostring(id)
  local seen = global('display_seen')
  local sure = false
  if now or type(seen[dkey]) ~= 'number' or os.time() - seen[dkey] >= SEEN_SECONDS then
    local runs = display_runs(display)
    if runs == false then
      -- what it said last, before the line the layer's own holding shell adds
      local why = ''
      pcall(function()
        local text = display:get_lines_as_text()
        why = core.last_line((text or ''):gsub('\n%[LLeMbas ended[^\n]*', ''))
      end)
      forget_display(tab_id, id, true, why)
      return nil
    end
    if runs == true then
      seen[dkey] = os.time()
      sure = true
    end
  end
  return display, core.session_from_vars(display:get_user_vars()), sure
end

-- Is this pane the display of its tab (the one the layer started)?
local function is_display(pane)
  local tab = pane:tab()
  return tab ~= nil and global('display')['t' .. tostring(tab_key(tab))] == pane:pane_id()
end

-- What a pane that runs LLeMbas publishes of its session, for the bar: of
-- the display, or of a pane whose program in front is the CLI itself. What
-- any other pane says of a session is not looked at.
local function own_session(pane)
  local session = core.session_from_vars(pane:get_user_vars())
  if session and (is_display(pane) or engine_in_front(pane)) then
    return session
  end
  return nil
end

local sweep_status

local function is_local(pane)
  local ok, name = pcall(function()
    return pane:get_domain_name()
  end)
  return not ok or name == 'local'
end

-- The pane's directory when it is a directory of this machine: a shell
-- reached over SSH inside a local pane reports its own, which says nothing here.
local_cwd = function(pane)
  if not is_local(pane) then
    return nil
  end
  -- the terminal's own answer, the one its drawing goes by too
  local n = native()
  if n and n.local_dir then
    local ok, dir = pcall(n.local_dir, pane)
    if ok then
      return type(dir) == 'string' and dir:sub(1, 1) == '/' and dir or nil
    end
  end
  local ok, value = pcall(function()
    return pane:get_current_working_dir()
  end)
  if not ok or value == nil then
    return nil
  end
  local host
  if type(value) == 'string' then
    host = value:match('^file://([^/]*)/')
  else
    pcall(function()
      host = value.host
    end)
  end
  local mine
  pcall(function()
    mine = wezterm.hostname()
  end)
  if not core.same_host(host, mine) then
    return nil
  end
  local cwd = core.cwd_from(value)
  if type(cwd) == 'string' and cwd:sub(1, 1) == '/' then
    return cwd
  end
  return nil
end

----------------------------------------------------------------------------
-- What the person chose, remembered (the engine's store: core, *What the
-- person chose*). Nothing here runs at start-up: see settings_awake.

-- How long what the store said of a directory is taken as it is.
local SETTINGS_SECONDS = 60

local function has_store(cli)
  local info = cli_info(cli)
  return info and core.cli_has(info, 'settings') or false
end

-- What is known of the CLI without asking it (nil when it was never asked):
-- with AI off nothing of the engine is started to find out.
local function known_info(cli)
  local cached = cli and global('cli_info')['c:' .. cli]
  if cached and cached.known then
    return { version = cached.version, contract = cached.contract, has = cached.has }
  end
  return nil
end

-- The file that says the person has chosen something through the terminal
-- before: in the terminal's own data directory. It is empty.
local function marker_path()
  local n = native()
  if n and n.data_dir then
    local ok, dir = pcall(n.data_dir)
    if ok and type(dir) == 'string' and dir ~= '' then
      return dir .. '/settings-chosen'
    end
  end
  return nil
end

-- May the store be read? Reading it starts the engine, so: not before the
-- first key or palette entry of LLeMbas in this run of the terminal - unless
-- the person chose something through the terminal before (the marker), which
-- is then to hold from the first prompt on. A terminal in which nobody ever
-- chose anything starts no process of ours.
local function settings_awake()
  local now = global('settings_now')
  if now.awake then
    return true
  end
  if not now.looked then
    now.looked = true
    local marker = marker_path()
    if marker and file_exists(marker) then
      now.awake = true
      return true
    end
  end
  return false
end

local function mark_chosen()
  local marker = marker_path()
  if marker and not file_exists(marker) then
    local f = io.open(marker, 'w')
    if f then
      f:close()
    end
  end
end

-- Ask the store about a directory and keep what it says (also that it did
-- not answer, so that it is not asked every second).
local function read_settings(cli, cwd)
  local ok, stdout = wezterm.run_child_process(core.settings_args(cli, cwd))
  local e = ok and type(stdout) == 'string' and core.settings_entry(json_decode(stdout)) or nil
  if not e then
    e = { failed = true }
  else
    -- what the store keeps for the whole machine, as far as this answer
    -- shows it: it applies in a directory that was not read yet
    local machine = global('settings_global')
    for _, s in ipairs(core.SETTINGS) do
      local from = e['f_' .. s.key]
      if from == 'global' then
        machine['k_' .. s.key] = e['v_' .. s.key]
      elseif from == 'default' then
        machine['k_' .. s.key] = nil
      end
    end
  end
  e.at = os.time()
  local now = global('settings_now')
  now.n = (type(now.n) == 'number' and now.n or 0) + 1
  if now.n > 64 then
    wezterm.GLOBAL.llembas_settings_cache = {}
    now.n = 1
  end
  global('settings_cache')[cwd] = e
  return not e.failed and e or nil
end

-- Make the settings of the pane's directory the ones that apply: read them
-- when they are not known or old (or `force`), and tell the terminal's own
-- part, for that pane. Called when the active pane or its directory
-- changes, and at every key of LLeMbas; it returns at once when nothing is
-- new. With AI off in that pane nothing is read - reading starts the
-- engine - unless `even_off` (the AI switch itself was just pressed).
local function follow(pane, force, even_off)
  if not pane then
    return
  end
  if not settings_awake() then
    push_pane(pane)
    return
  end
  local cwd = local_cwd(pane)
  if not cwd then
    push_pane(pane)
    return
  end
  local now = global('settings_now')
  local cached = global('settings_cache')[cwd]
  local fresh = cached and type(cached.at) == 'number' and os.time() - cached.at < SETTINGS_SECONDS
  if (fresh and not force) or not (even_off or M.is_on('ai', pane)) then
    now.cwd = cwd
    push_pane(pane)
    return
  end
  -- one reading at a time; a reading that never came back is given up on
  if type(now.busy) == 'number' and os.time() - now.busy < 15 then
    return
  end
  local cli = M.find_cli()
  now.busy = os.time()
  local ok, err = pcall(function()
    if cli and has_store(cli) then
      read_settings(cli, cwd)
    end
  end)
  now.busy = false
  if not ok then
    wezterm.log_warn('LLeMbas: the settings could not be read: ' .. tostring(err))
  end
  if not global('settings_cache')[cwd] then
    -- a CLI without the store, or one that failed: not looked at again for a while
    global('settings_cache')[cwd] = { failed = true, at = os.time() }
  end
  now.cwd = cwd
  if M.engine_explains() ~= now.debug then
    -- learnt now what the engine can say of its decisions
    push_native()
  end
  push_pane(pane)
end

-- Keep what the person chose. level: 'here' (the pane's directory),
-- 'everywhere' (this machine), or nil: here when this directory already has
-- settings of its own, else everywhere. Returns what to add to the word said
-- about it (where it was kept).
local function remember(pane, key, value, level)
  local choice = global('choice')
  -- With AI off the engine is not started to keep a choice (it holds until
  -- the terminal closes) - but for the AI switch itself.
  if key ~= 'ai' and not M.is_on('ai', pane) then
    choice['k_' .. key] = value
    push_native()
    push_pane(pane)
    return core.messages.kept_session
  end
  local cli = M.find_cli()
  if not (cli and has_store(cli)) then
    choice['k_' .. key] = value
    push_native()
    push_pane(pane)
    local told = global('told')
    if cli and not told.remember then
      told.remember = true
      wezterm.log_warn('LLeMbas: ' .. core.messages.settings_session)
      return core.messages.remember_needs_cli
    end
    return ''
  end
  global('settings_now').awake = true
  local cwd = local_cwd(pane)
  local dir = cwd
  if not level then
    -- where the settings that apply here already are: that may be a
    -- directory above this one, and the choice joins them there
    local e = cwd and global('settings_cache')[cwd]
    if e and not e.failed and type(e.directory) == 'string' and e.directory:sub(1, 1) == '/' then
      level = 'here'
      dir = e.directory
    else
      level = 'everywhere'
    end
  end
  if level == 'here' and not dir then
    level = 'everywhere'
  end
  local args = core.settings_set_args(cli, level, dir, key, value)
  local ok = args and wezterm.run_child_process(args)
  if not ok then
    choice['k_' .. key] = value
    push_native()
    push_pane(pane)
    return core.messages.remember_failed
  end
  mark_chosen()
  -- our own writing: what was known of every directory is old now
  wezterm.GLOBAL.llembas_settings_cache = {}
  wezterm.GLOBAL.llembas_settings_global = {}
  global('settings_now').n = 0
  if cwd then
    -- what was chosen for this run only no longer stands in the store's way
    choice['k_' .. key] = nil
    follow(pane, true, key == 'ai')
  else
    -- a pane whose directory is not this machine's: the store is not read
    -- for it, so the choice holds here as chosen
    choice['k_' .. key] = value
  end
  push_native()
  push_pane(pane)
  return level == 'here' and core.messages.kept_here or core.messages.kept_everywhere
end

-- The environment as the status directory is found from, without the one
-- variable that names it: a terminal started from a pane of another has
-- that one's in its own environment, and must not share its records. Every
-- pane of this terminal is given this terminal's own (apply, below).
local function getenv_own(name)
  if name == 'LLEMBAS_TERM_STATUS_DIR' then
    return nil
  end
  return os.getenv(name)
end

-- Where the panes' status records of this run of the terminal are: always
-- this process's own directory.
local function status_dir()
  local base = core.status_dir(getenv_own, wezterm.home_dir)
  local pid
  pcall(function()
    pid = wezterm.procinfo.pid()
  end)
  return core.status_dir_of(base, pid)
end

-- Records of terminals that are gone: their directories are removed (the
-- records in them, then the directory), when a display is about to start.
sweep_status = function()
  local base = core.status_dir(getenv_own, wezterm.home_dir)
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
          local name = f:match('([^/]+)$') or ''
          if name:match('^pane%-%d+%.status') or name:match('^pane%-%d+%.input') then
            os.remove(f)
          end
        end
        os.remove(dir)
      end
    end
  end
end

-- The mode a display is started in: what the person last chose, else the option.
local function wanted_mode(pane)
  local chosen = M.value('mode', pane)
  if core.MODES[chosen] then
    return chosen
  end
  return opts.mode
end

-- Start the display to the right of `pane`. The focus stays where it was.
-- The pane it runs in is remembered by its id, with the command started in
-- it: that pane, while that command runs there, is the display of this tab
-- and nothing else ever is.
local function start_display(window, pane, cli, context_path)
  local tab = pane:tab()
  local id = tab and tab_key(tab) or 0
  local tkey = 't' .. tostring(id)
  local seeds = global('choice')
  if type(seeds.seed) ~= 'number' then
    seeds.seed = os.time()
  end
  local fresh = global('fresh')
  local args = core.display_args(cli, {
    window = core.window_id(seeds.seed, id),
    pane = pane:pane_id(),
    context = context_path,
    mode = wanted_mode(pane),
    -- the chat model chosen in the terminal; none: the engine's own choice
    model = M.value('main_model', pane),
    new = fresh[tkey] == true,
  })
  fresh[tkey] = false
  sweep_status()
  -- the pane of a display that ended, kept for its last sentence: closed now
  local dead = global('display_dead')[tkey]
  if type(dead) == 'number' and tab then
    for _, p in ipairs(tab:panes()) do
      if p:pane_id() == dead and dead ~= pane:pane_id() then
        window:perform_action(act.CloseCurrentPane { confirm = false }, p)
      end
    end
  end
  global('display_dead')[tkey] = nil
  local started = is_windows() and args or core.held(args)
  local display = pane:split {
    direction = 'Right',
    size = core.setting_value('display_width', M.value('display_width', pane)) or opts.display.width,
    args = started,
    -- a directory of this machine: a pane's shell reached over SSH reports
    -- one of another machine, which the context names as such (its host)
    cwd = local_cwd(pane) or wezterm.home_dir,
  }
  if display then
    local dkey = 'd' .. tostring(display:pane_id())
    global('display_context')[dkey] = context_path or ''
    global('display')[tkey] = display:pane_id()
    global('display_args')[dkey] = core.join_args(started)
    global('display_cli')[dkey] = cli
    global('display_real')[dkey] = real_path(cli) or ''
    global('display_started')[dkey] = os.time()
    -- whose display it is: where a word about it is shown
    global('display_for')[dkey] = pane:pane_id()
    -- the person goes on typing in their own pane
    pcall(function()
      pane:activate()
    end)
  end
  return display
end

-- THE one place anything is written to a display: a question, the path of a
-- context file, an answer, a model or a mode. `sure` is display_of's third
-- result of a call made with `now`: the engine was seen in front of that
-- pane a moment ago. Without it nothing is written, and that is said.
local function write_display(window, pane, display, sure, bytes)
  if not (display and sure == true and type(bytes) == 'string') then
    say(window, pane, core.messages.display_unsure)
    return false
  end
  display:send_text(bytes)
  return true
end

-- A question for a display that is still starting: it is sent when the pane
-- first says that it is idle (user-var-changed, below), with the context
-- file gathered for it; dropped after a minute, and its file with it. A
-- display that ends before it is idle gives the question back.
local PENDING_SECONDS = 60

local function send_when_ready(pane, text, path, screen)
  local key = pane_key(pane:pane_id())
  local old = global('pending_path')[key]
  if type(old) == 'string' and old ~= '' and old ~= path then
    -- only the newest question waits: the context of the one before goes
    os.remove(old)
  end
  global('pending_at')[key] = os.time()
  global('pending_text')[key] = text
  global('pending_path')[key] = path or ''
  global('pending_screen')[key] = screen == true
end

-- The display said that it is idle: the question that waited for it is sent.
-- `pane` is the pane that said so, which counts only when it is the display
-- the layer started and the engine is seen in front of it now.
local function deliver_pending(window, pane)
  local key = pane_key(pane:pane_id())
  local texts = global('pending_text')
  local text = texts[key]
  if type(text) ~= 'string' or text == '' then
    return
  end
  local display, _, sure = display_of(pane, true)
  if not display or display:pane_id() ~= pane:pane_id() or not sure then
    return
  end
  texts[key] = ''
  local path = global('pending_path')[key]
  global('pending_path')[key] = nil
  if type(path) ~= 'string' or path == '' then
    path = nil
  end
  local at = global('pending_at')[key]
  if type(at) ~= 'number' or os.time() - at > PENDING_SECONDS then
    if path then
      os.remove(path)
    end
    return
  end
  if not write_display(window, pane, display, sure, core.ask_bytes(text, path)) and path then
    os.remove(path)
  end
end

----------------------------------------------------------------------------
-- Terminal context

-- The directory the context files live in: the terminal's own runtime
-- directory (where its socket is), which only the person can read.
local function runtime_dir()
  local sock = os.getenv 'LLEMBAS_TERM_UNIX_SOCKET'
  if sock and sock ~= '' then
    local dir = sock:match('^(.*)[/\\][^/\\]+$')
    if dir and dir ~= '' then
      return dir
    end
  end
  local xdg = os.getenv 'XDG_RUNTIME_DIR'
  if xdg and xdg ~= '' then
    return xdg .. '/llembas-term'
  end
  return wezterm.home_dir .. '/.local/share/llembas-term'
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

-- Context files left behind (a question that was never sent, a display that
-- never read its file) are removed once they are ten minutes old: looked
-- for at the first status update of a run, then at most once a minute
-- while this run has written any.
local SWEEP_SECONDS = 60
local function sweep_contexts()
  local g = global('context_files')
  local now = os.time()
  if g.swept and (not g.written or now - g.swept < SWEEP_SECONDS) then
    return
  end
  g.swept = now
  sweep(runtime_dir(), now)
end

-- The machine a pane's shell is on, by what it reported (OSC 7), when that
-- is another machine than this one (a shell reached over SSH inside a
-- local pane); nil for this machine or when it is not known.
local function remote_host(pane)
  local ok, value = pcall(function()
    return pane:get_current_working_dir()
  end)
  if not ok or value == nil then
    return nil
  end
  local host
  if type(value) == 'string' then
    host = value:match('^file://([^/]*)/')
  else
    pcall(function()
      host = value.host
    end)
  end
  if type(host) ~= 'string' or host == '' then
    return nil
  end
  local mine
  pcall(function()
    mine = wezterm.hostname()
  end)
  if core.same_host(host, mine) then
    return nil
  end
  return core.one_line(host, 255)
end

-- What the pane's own shell said of a command block (its status records,
-- kept in status_changed): the seq of the prompt it was typed at, and how
-- it ended.
local function block_known(pane)
  local pk = pane_key(pane:pane_id())
  local seqs, exits = global('block_seq'), global('block_exit')
  return function(zone)
    local seq = seqs[pk .. ':' .. tostring(zone.start_y)]
    if type(seq) ~= 'number' then
      return nil, nil
    end
    return seq, exits[pk .. ':' .. tostring(seq)]
  end
end

-- What the pane shows, as the table of the context file; or nil and why not
-- ('off', 'private', 'password', 'empty': nothing to send).
--   explicit_screen: the person asked about the screen itself, so the visible
--   screen is taken even from a full-screen program.
--   v2: the engine reads version 2 (the shell's host, each block's seq).
function M.gather_context(pane, explicit_screen, v2)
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
    end, limits, block_known(pane))
    want_screen = #blocks == 0
  end
  if want_screen then
    -- a line of it that looks as if it holds a secret is left out
    screen = core.scrub(core.tail(core.clean(pane:get_lines_as_text(), true), limits.screen_lines, limits.output_bytes))
  end

  local shell
  local ok, program = pcall(function()
    return pane:get_foreground_process_name()
  end)
  if ok then
    shell = core.shell_name(program)
  end

  -- a full-screen program, its screen not asked about: nothing at all, and
  -- the question goes alone (core.context says 'empty')
  return core.context {
    version = v2 and core.CONTEXT_VERSION_2 or core.CONTEXT_VERSION,
    pane = pane:pane_id(),
    cwd = pane_cwd(pane),
    shell = shell,
    host = remote_host(pane),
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
  global('context_files').written = true
  return path
end

----------------------------------------------------------------------------
-- Ask the model

-- How long what the display asks must have stood unchanged before a key
-- answers it, where the engine does not number what it asks: an answer is
-- for what the person read, not for what replaced it a moment before.
local ASK_SETTLE_SECONDS = 2

-- What the display of this tab asks now was seen (its lembas_ask changed):
-- kept with the moment, for asked_settled.
local function note_ask(display, value)
  local dkey = 'd' .. tostring(display:pane_id())
  local asked = core.parse_ask(value)
  global('ask_raw')[dkey] = asked and asked.raw or ''
  global('ask_seen')[dkey] = os.time()
end

-- May an answer be given to `asked` (what the display asks now)? With a
-- number from the engine, yes: it goes with the answer, and the engine
-- refuses it for anything else. Without one: only when it is what stood
-- there for a moment already.
local function asked_settled(display, asked)
  if asked.id then
    return true
  end
  local dkey = 'd' .. tostring(display:pane_id())
  local raw, seen = global('ask_raw')[dkey], global('ask_seen')[dkey]
  if raw == nil then
    -- not seen change since the layer was loaded: what stands is what was there
    return true
  end
  return raw == asked.raw and type(seen) == 'number' and os.time() - seen >= ASK_SETTLE_SECONDS
end

-- The ask line again, with the question in it and why it came back.
local give_back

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

  -- A pane in which the CLI itself runs (opened whole, in a tab) has its own
  -- line for questions. Nothing is written into it from here: by the
  -- process in front of it, never by what the pane says of itself.
  if not is_display(pane) and engine_in_front(pane) then
    say(window, pane, core.messages.cli_pane)
    return
  end

  if not cli_has_display(window, pane, cli) then
    return
  end

  local display, session, sure = display_of(pane, true)
  local asked = session and session.state == 'asking' and session.ask or nil
  if asked and asked.kind == 'placed' then
    -- the turn waits for what they do with the command at their prompt
    say(window, pane, core.messages.placed_first)
    return
  end
  if asked and asked.kind == 'question' then
    -- what is typed on the ask line answers the question card: a number of
    -- its options, n to skip it, or words
    if not asked_settled(display, asked) then
      say(window, pane, core.messages.ask_changed)
      return
    end
    write_display(window, pane, display, sure, core.question_answer(question) or core.ask_bytes(question))
    return
  end
  if session and session.state == 'asking' then
    say(
      window,
      pane,
      string.format(core.messages.answer_first, key_name('approve', 'LLeMbas: approve'), key_name('deny', 'LLeMbas: deny'))
    )
    return
  end

  -- asked from the display's own pane: the question alone, nothing of it is read
  local from_display = display ~= nil and display:pane_id() == pane:pane_id()

  local path
  if not from_display then
    local info = cli_info(cli)
    local ctx, why = M.gather_context(pane, explicit_screen, info and core.cli_has(info, 'context2'))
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
    -- 'empty' (a full-screen program whose screen was not asked about) and
    -- 'off': the question goes alone, as the README says
  end

  if display then
    -- hidden behind a zoomed pane: shown again, the answer is about to come
    window:perform_action(act.SetPaneZoomState(false), pane)
    if session then
      -- idle: a new turn. In a turn: words added to it, as the display takes them.
      if not write_display(window, pane, display, sure, core.ask_bytes(question, path)) and path then
        os.remove(path)
      end
    else
      -- still starting: only the newest question waits for it, with its context
      send_when_ready(display, question, path, explicit_screen)
    end
    return
  end

  local new_display = start_display(window, pane, cli, path)
  if new_display then
    send_when_ready(new_display, question, nil, explicit_screen)
  else
    if path then
      os.remove(path)
    end
    give_back(window, pane, question, explicit_screen, core.messages.given_back)
  end
end

-- The model and mode a question would be answered with, for the ask line.
-- `chosen`: a model or mode picked this moment, which a running display has
-- not said of itself yet.
-- `known_only`: from what is known without starting a process (the ask
-- line opens before anything is asked of the engine).
local function ask_prefix(pane, screen, chosen, known_only)
  local model, mode
  local _, session = display_of(pane)
  if session then
    model, mode = session.model, session.mode
  end
  if chosen then
    model, mode = chosen.model or model, chosen.mode or mode
  end
  if not model then
    model = M.value('main_model', pane)
  end
  if not model then
    local cached = global('models')
    if known_only then
      model = cached.known and cached.main ~= '' and cached.main or nil
    else
      local cli = M.find_cli()
      local models = cli and terminal_models(cli) or nil
      model = models and models.main ~= '' and models.main or nil
    end
  end
  return core.ask_prefix(model, mode or wanted_mode(pane), screen)
end

-- The ask key: the terminal turns the line the person is on into the ask
-- line, in its place. Without that part of the terminal (not in the window's
-- program), a one-line prompt.
local function ask_key(event, description, screen)
  return function(window, pane)
    if not ai_on(window, pane) then
      return
    end
    if not is_display(pane) and engine_in_front(pane) then
      say(window, pane, core.messages.cli_pane)
      return
    end
    local n = native()
    if n and n.ask_line then
      -- what this ask line is about, for a model or mode chosen while it is there
      local key = pane_key(pane:pane_id())
      global('ask_screen')[key] = screen == true
      global('ask_mode')[key] = ''
      -- The line opens at once, from what is known: what is typed from now
      -- on is the question, never the shell's. Then the settings and the
      -- model are asked of the engine, and the prefix follows when they come.
      local first = ask_prefix(pane, screen, nil, true)
      local ok = pcall(n.ask_line, window, pane, { prefix = first, event = event })
      if ok then
        follow(pane)
        local full = ask_prefix(pane, screen)
        if full ~= first and n.ask_prefix then
          pcall(n.ask_prefix, window, pane, full)
        end
        return
      end
    end
    follow(pane)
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

-- Is the line of this pane the ask line now? Only the terminal's own part knows.
local function asking(pane)
  local n = native()
  if not (n and n.ask_active and n.ask_prefix) then
    return false
  end
  local ok, active = pcall(n.ask_active, pane:pane_id())
  return ok and active == true
end

-- The ask line again, with the question in it, saying why it came back:
-- the question is never lost without a word. Without the terminal's own
-- part, a message with the question.
-- Returns false when the pane's line is the ask line already (the person is
-- asking something else): then it is given back later.
give_back = function(window, pane, question, screen, why)
  if asking(pane) then
    return false
  end
  local n = native()
  local event = screen and EV.ask_screen_line or EV.ask_line
  local reason = core.one_line(why or '', 120)
  if n and n.ask_line then
    local key = pane_key(pane:pane_id())
    global('ask_screen')[key] = screen == true
    global('ask_mode')[key] = ''
    local prefix = ask_prefix(pane, screen, nil, true)
    if reason ~= '' then
      prefix = reason .. '  ·  ' .. prefix
    end
    if pcall(n.ask_line, window, pane, { prefix = prefix, event = event, text = question }) then
      return true
    end
  end
  tell(window, pane, reason .. '\r\n\r\n' .. core.one_line(question, 400))
  return true
end

-- A model or mode was chosen while the ask line is there: what stands before
-- the question says so at once. Returns true when it was an ask line.
local function refresh_ask(window, pane, chosen)
  if not asking(pane) then
    return false
  end
  local screen = global('ask_screen')[pane_key(pane:pane_id())] == true
  pcall(native().ask_prefix, window, pane, ask_prefix(pane, screen, chosen))
  return true
end

----------------------------------------------------------------------------
-- The display, from the person's own pane

-- The display and its session when one runs in this tab, looked at now
-- (what follows writes to it); nil after a word to the person when none does.
local function need_display(window, pane)
  local display, session, sure = display_of(pane, true)
  if display and session then
    return display, session, sure
  end
  say(window, pane, core.messages.no_display)
  return nil
end

local function answer(which)
  return function(window, pane)
    if not ai_on(window, pane) then
      return
    end
    local display, session, sure = need_display(window, pane)
    if not display then
      return
    end
    if session.ask and session.ask.kind == 'placed' then
      -- nothing to allow: the command is at their prompt, and theirs to run
      say(window, pane, core.messages.placed_first)
      return
    end
    if session.state ~= 'asking' or not session.ask then
      say(window, pane, core.messages.nothing_waits)
      return
    end
    if session.ask.kind == 'question' then
      -- allowing does not answer a question: the ask line does
      say(window, pane, string.format(core.messages.answer_on_line, key_name('ask', 'LLeMbas: ask the model')))
      return
    end
    -- the answer is for what was shown: numbered by the engine, or what
    -- stood unchanged for a moment
    if not asked_settled(display, session.ask) then
      say(window, pane, core.messages.ask_changed)
      return
    end
    write_display(window, pane, display, sure, core.answer_line(which, session.ask.id))
  end
end

local function stop(window, pane)
  if not ai_on(window, pane) then
    return
  end
  local display, _, sure = need_display(window, pane)
  if display then
    write_display(window, pane, display, sure, core.DISPLAY_KEYS.stop)
  end
end

local function new_conversation(window, pane)
  if not ai_on(window, pane) then
    return
  end
  local display, session, sure = display_of(pane, true)
  if display and session then
    if session.state ~= 'idle' then
      say(window, pane, core.messages.busy)
      return
    end
    write_display(window, pane, display, sure, core.display_line 'new')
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
    start_display(window, pane, cli, nil)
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
      info, version = cli_info(cli, true)
    end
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

local function model_picked(which, level)
  return function(window, pane, id)
    if not core.is_model_ref(id) or not M.is_on('ai', pane) then
      return
    end
    local cli = need_cli(window, pane)
    if not cli then
      return
    end
    local kept = ''
    if has_store(cli) then
      kept = remember(pane, which == 'main' and 'main_model' or 'autocomplete_model', id, level)
    else
      -- a CLI without the store keeps the terminal's two models itself
      wezterm.run_child_process(core.models_set_args(cli, which, id))
      terminal_models(cli, true)
    end
    if which == 'main' then
      local display, session, sure = display_of(pane, true)
      if display and session then
        if session.state == 'idle' then
          write_display(window, pane, display, sure, core.display_line('model', id))
        else
          say(window, pane, core.messages.busy)
          return
        end
      end
    end
    -- on the ask line the line itself says it: the model stands before the question
    if which == 'main' and refresh_ask(window, pane, { model = id }) then
      return
    end
    say(window, pane, string.format(core.messages.model_set, id) .. kept)
  end
end

local function level_title(title, level)
  if level == 'here' then
    return title .. ' (for this directory)'
  elseif level == 'everywhere' then
    return title .. ' (for this machine)'
  end
  return title
end

local function choose_mode(pick_event, level)
  return function(window, pane)
    if not ai_on(window, pane) then
      return
    end
    -- what manual means depends on the engine: one that places a command at
    -- the prompt, or an older one that asks in the display first
    local cli = M.find_cli()
    local info = cli and cli_info(cli)
    local manual = 'manual  ·  every command is asked before it is typed'
    if info and core.cli_has(info, 'placed') then
      manual = 'manual  ·  a command is placed at your prompt: Enter runs it, or change or dismiss it'
    end
    window:perform_action(
      act.InputSelector {
        title = level_title('LLeMbas: mode', level),
        choices = {
          { id = 'manual', label = manual },
          { id = 'auto', label = 'auto  ·  commands the rules allow are typed and entered without asking' },
        },
        action = act.EmitEvent(pick_event),
      },
      pane
    )
  end
end

local function mode_picked(level)
  return function(window, pane, id)
    if not core.MODES[id] then
      return
    end
    local kept = remember(pane, 'mode', id, level)
    local display, session, sure = display_of(pane, true)
    if display and session then
      write_display(window, pane, display, sure, core.display_line('mode', id))
    end
    global('ask_mode')[pane_key(pane:pane_id())] = id
    if refresh_ask(window, pane, { mode = id }) then
      return
    end
    say(window, pane, string.format(core.messages.mode_set, id) .. kept)
  end
end

-- The mode key. On the ask line: the other mode, at once - it stands before
-- the question, the question about to be sent is answered in it, a running
-- display is told, and it is remembered as a mode picked from the list is
-- (for this directory where it has settings of its own, else for the
-- machine). Returns false when the pane's line is not the ask line: then the
-- key is not ours.
local function mode_next(window, pane)
  if not asking(pane) or not M.is_on('ai', pane) then
    return false
  end
  global('settings_now').awake = true
  follow(pane)
  local key = pane_key(pane:pane_id())
  local now = global('ask_mode')[key]
  if not core.MODES[now] then
    local _, session = display_of(pane)
    now = session and core.MODES[session.mode] and session.mode or wanted_mode(pane)
  end
  mode_picked(nil)(window, pane, now == 'auto' and 'manual' or 'auto')
  return true
end

-- The display's part of the pane it opens beside.
local WIDTHS = { 0.25, 0.33, 0.4, 0.5, 0.6 }

local function choose_width(pick_event, level)
  return function(window, pane)
    local choices = {}
    for i, w in ipairs(WIDTHS) do
      choices[i] = { id = core.setting_text('display_width', w), label = core.setting_shown('display_width', w) }
    end
    window:perform_action(
      act.InputSelector {
        title = level_title('LLeMbas: display width', level),
        choices = choices,
        action = act.EmitEvent(pick_event),
      },
      pane
    )
  end
end

local function width_picked(level)
  return function(window, pane, id)
    local width = core.setting_value('display_width', id)
    if not width then
      return
    end
    local kept = remember(pane, 'display_width', width, level)
    say(window, pane, string.format(core.messages.width_set, core.setting_shown('display_width', width)) .. kept)
  end
end

-- What applies in this pane and where each comes from, with a line that
-- forgets what this directory has of its own.
local function show_settings(window, pane)
  follow(pane, true)
  local cli = M.find_cli()
  local store
  if M.is_on('ai', pane) then
    store = cli and has_store(cli)
  else
    local info = known_info(cli)
    store = info and core.cli_has(info, 'settings') or false
  end
  local e = settings_entry(pane)
  local choices = {}
  for _, s in ipairs(core.SETTINGS) do
    local value, from, path = M.value(s.key, pane)
    choices[#choices + 1] = { id = 'k:' .. s.key, label = core.setting_line(s.key, value, from, path) }
  end
  if store and e and e.directory ~= '' then
    choices[#choices + 1] = { id = 'forget', label = "Forget this directory's own settings  ·  " .. core.one_line(e.directory, 60) }
  end
  choices[#choices + 1] = { id = 'close', label = 'Close' }
  local about = core.messages.settings_about
  if not store then
    about = core.messages.settings_session
  end
  window:perform_action(
    act.InputSelector {
      title = 'LLeMbas: settings',
      description = about .. '\r\n',
      choices = choices,
      action = act.EmitEvent(EV.settings_pick),
    },
    pane
  )
end

local function settings_picked(window, pane, id)
  if id ~= 'forget' or not ai_on(window, pane) then
    return
  end
  local cli = M.find_cli()
  local cwd = local_cwd(pane)
  local e = settings_entry(pane)
  if not (cli and cwd and has_store(cli) and e and e.directory ~= '') then
    say(window, pane, core.messages.nothing_to_forget)
    return
  end
  -- the entry itself, which may be kept for a directory above this one
  wezterm.run_child_process(core.settings_forget_args(cli, e.directory))
  wezterm.GLOBAL.llembas_settings_cache = {}
  global('settings_now').n = 0
  follow(pane, true)
  push_native()
  say(window, pane, core.messages.forgot)
end

-- The AI's autocomplete, in words: is it on and by whose choice, the engine
-- and the model it would use, when it last asked and what came back.
local function autocomplete_status(window, pane)
  follow(pane)
  local lines = {}
  local ai, ai_from, ai_path = M.value('ai', pane)
  local on, on_from, on_path = M.value('autocomplete', pane)
  if ai and on then
    lines[#lines + 1] = 'AI autocomplete is on.'
  elseif on then
    lines[#lines + 1] = 'AI autocomplete is switched on, but AI is off: nothing is asked.'
  else
    lines[#lines + 1] = 'AI autocomplete is off: "LLeMbas: AI autocomplete on/off" in the command palette turns it on.'
  end
  lines[#lines + 1] = core.setting_line('ai', ai, ai_from, ai_path)
  lines[#lines + 1] = core.setting_line('autocomplete', on, on_from, on_path)
  if M.is_private(pane:pane_id()) then
    lines[#lines + 1] = 'This pane is private: nothing of it is sent.'
  end
  local engine = M.find_cli()
  local engine_info
  if M.is_on('ai', pane) then
    engine_info = engine and cli_info(engine)
  else
    engine_info = known_info(engine)
  end
  if core.cli_before_contract(engine_info) then
    lines[#lines + 1] = string.format(core.messages.contract_old_short, engine_info.contract, core.CONTRACT)
  end
  lines[#lines + 1] = 'It needs the shell integration (it marks the line you type), the cursor at the end of the line,'
  lines[#lines + 1] = 'three characters or more, and no suggestion from your own history for that line.'
  local n = native()
  if n and n.complete_status then
    local ok, text = pcall(n.complete_status)
    if ok and type(text) == 'string' then
      for line in (text .. '\n'):gmatch('([^\n]*)\n') do
        if line ~= '' then
          lines[#lines + 1] = core.clean(line, false)
        end
      end
    end
  else
    lines[#lines + 1] = core.messages.needs_terminal
  end
  tell(window, pane, table.concat(lines, '\r\n'))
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

local function switch(name, level)
  return function(window, pane)
    local on = not M.is_on(name, pane)
    local kept = remember(pane, name, on, level)
    push_native()
    local n = native()
    if name ~= 'ai' and not (n and n.configure) then
      tell(window, pane, core.messages.needs_terminal)
      return
    end
    say(window, pane, string.format(core.messages.switched, SWITCH_NAMES[name], on and 'on' or 'off') .. kept)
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

-- The record in the pane's status file, as a shell of this machine (or the
-- terminal, below) wrote it; nil when there is none.
local function status_file(pane)
  local dir = status_dir()
  if not dir then
    return nil
  end
  local f = io.open(dir .. '/' .. core.status_file_name(pane:pane_id()), 'r')
  if not f then
    return nil
  end
  local rec = core.parse_status(f:read(core.LIMITS.status_bytes) or '')
  f:close()
  return rec
end

-- Does the process that wrote a record still run? Where that cannot be
-- known (no /proc), a record the shell wrote is taken as its own.
local function pid_alive(pid)
  if type(pid) ~= 'number' or is_windows() then
    return false
  end
  local f = io.open(string.format('/proc/%d/stat', pid), 'r')
  if f then
    f:close()
    return true
  end
  local self = io.open('/proc/self/stat', 'r')
  if self then
    self:close()
    return false
  end
  return true
end

-- Keep the pane's status file as the record says, when no shell of this
-- machine keeps it (a shell on another machine says it by user variable
-- only). Only with AI on: its one reader is LLeMbas. Never over a record a
-- local shell wrote and still keeps (core.status_authority): the caller
-- has looked.
local function store_status(pane, rec, have)
  local dir = status_dir()
  if not dir then
    return
  end
  if core.same_status(have, rec) and have.via ~= nil then
    return -- written already
  end
  local path = dir .. '/' .. core.status_file_name(pane:pane_id())
  local tmp = path .. '.term'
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

-- What the pane's own shell said of a command, for the context file
-- (version 2): the seq of the prompt it was typed at, by where its line
-- starts on the screen, and how it ended. Kept for a few hundred commands.
local function note_block(pane, rec)
  local pk = pane_key(pane:pane_id())
  local count = global('block_count')
  count.n = (type(count.n) == 'number' and count.n or 0) + 1
  if count.n > 2000 then
    wezterm.GLOBAL.llembas_block_seq = {}
    wezterm.GLOBAL.llembas_block_exit = {}
    count.n = 0
  end
  if rec.state == 'running' then
    -- the command now running is the last input line of the pane
    local ok, zones = pcall(function()
      return pane:get_semantic_zones()
    end)
    if ok and type(zones) == 'table' then
      for i = #zones, 1, -1 do
        local z = zones[i]
        if type(z) == 'table' and z.semantic_type == 'Input' and type(z.start_y) == 'number' then
          global('block_seq')[pk .. ':' .. tostring(z.start_y)] = rec.seq
          break
        end
      end
    end
  elseif rec.state == 'prompt' and rec.ran and rec.exit and rec.seq > 0 then
    global('block_exit')[pk .. ':' .. tostring(rec.seq - 1)] = rec.exit
  end
end

local sync_hint

-- The pane said where its shell stands (its status record, by user
-- variable). What a pane says is only what it says: a shell of this machine
-- that writes its own file is the authority, and the history, the input
-- mark and the blocks' numbers come from its file alone (S1 of the review).
local function status_changed(window, pane, value)
  local said = core.parse_status(value)
  if not said then
    return
  end
  local here = is_local(pane)
  local file = here and status_file(pane) or nil
  local authority = here and core.status_authority(file, file and pid_alive(file.pid)) or 'pane'
  local rec = authority == 'shell' and file or said
  -- the shell's record seen before (a variable said again, or forged while
  -- the shell's file stands): nothing new follows from it
  local seen = global('status_seen')
  local moment = string.format('%s:%d:%s', rec.id, rec.seq, rec.state)
  local again = authority == 'shell' and seen[pane_key(pane:pane_id())] == moment
  if authority == 'shell' then
    seen[pane_key(pane:pane_id())] = moment
  end
  local ai = M.is_on('ai', pane)
  -- where this shell stands, for a hint that belongs to one prompt
  global('status_at')[pane_key(pane:pane_id())] = string.format('%s:%d:%s', rec.id, rec.seq, rec.state)
  if rec.state == 'prompt' then
    -- a shell at its prompt is the program in front: an editor that went
    -- without saying so (it was killed) no longer has the pane's keys
    global('ide_gone')[pane_key(pane:pane_id())] = true
  end
  -- For the terminal's own part: where the shell stands (a suggestion is
  -- drawn and taken only at a prompt), and the directory in which it writes
  -- the pane's input mark - only with AI on (its one reader is LLeMbas) and
  -- only for a record the pane's own shell keeps: the mark decides whether
  -- LLeMbas may place a command there.
  local n0 = native()
  if n0 and n0.status then
    local dir = (ai and authority == 'shell') and status_dir() or nil
    local shown = rec
    if authority == 'shell' and rec.state == 'running' and said.state == 'prompt' and said.id ~= rec.id then
      -- a shell started from the pane's own (over ssh, say) is at its
      -- prompt: suggestions may be drawn there - nothing more, no mark
      shown, dir = said, nil
    end
    pcall(n0.status, pane:pane_id(), shown.id, shown.seq, shown.state, dir)
  end
  sync_hint(window, pane)
  -- a new prompt of the pane the person is in: its directory may be another
  if rec.state == 'prompt' then
    local active
    pcall(function()
      active = window:active_pane()
    end)
    if not active or active:pane_id() == pane:pane_id() then
      follow(pane)
    end
  end
  if again then
    return
  end
  if ai and here then
    if authority == 'shell' then
      if opts.context.enabled and not M.is_private(pane:pane_id()) then
        note_block(pane, rec)
      end
    else
      -- no shell of this machine keeps this pane's record: the terminal
      -- keeps what the pane said, marked as that (via=uservar)
      store_status(pane, said, file)
    end
  end
  -- A command line ran and has ended: the terminal remembers it for its
  -- suggestions (it reads the line from the pane's own screen) - only by
  -- the record of the pane's own shell, never by what the pane merely said.
  if
    authority == 'shell'
    and rec.state == 'prompt'
    and rec.ran
    and opts.history.enabled
    and not M.is_private(pane:pane_id())
  then
    local n = native()
    if n and n.command_ended then
      pcall(n.command_ended, pane, rec.exit or -1, rec.cwd or '')
    end
  end
end

----------------------------------------------------------------------------
-- A word that stands where the person is, for as long as it holds: LLeMbas
-- waits for an answer (with the keys that give it), or a command it placed at
-- their prompt waits for them. Drawn by the terminal at the cursor's row;
-- nothing is written to the pane.

-- The pane of the person a display belongs to: the one it was started from
-- while that is in the tab, else the active pane, else any other pane.
local function person_pane(window, display, tab)
  local did = display:pane_id()
  local started_from = global('display_for')['d' .. tostring(did)]
  local active
  pcall(function()
    active = window:active_pane()
  end)
  local active_id = active and active:pane_id()
  local first, has_active
  for _, p in ipairs(tab:panes()) do
    local id = p:pane_id()
    if id ~= did then
      if id == started_from then
        return id
      end
      first = first or id
      has_active = has_active or id == active_id
    end
  end
  return has_active and active_id or first
end

-- What stands in the person's pane for this display's state; nil for nothing.
local function hint_for(session, pane)
  local asked = session and session.ask
  if not asked or not M.is_on('ai', pane) then
    return nil
  end
  if asked.kind == 'placed' then
    return core.messages.placed, true
  end
  if asked.kind == 'question' then
    return string.format(core.messages.asks_question, asked.text), false
  end
  -- the engine cuts a long value and marks it so: the rest is in the display
  local text = asked.text:find('\226\128\166$') and core.messages.asks_cut or core.messages.asks
  return string.format(text, asked.text, key_name('approve', 'LLeMbas: approve'), key_name('deny', 'LLeMbas: deny')), false
end

-- Make what stands in the tab of `pane` what its display says now.
sync_hint = function(window, pane)
  local n = native()
  if not (n and n.hint) or not pane then
    return
  end
  local tab = pane:tab()
  if not tab then
    return
  end
  local display, session = display_of(pane)
  if not display then
    return -- a display that is gone takes its word with it (the terminal sees to that)
  end
  local did = display:pane_id()
  local key = 'd' .. tostring(did)
  local shown = global('hint')
  local text, gentle = hint_for(session, pane)
  local target = text and person_pane(window, display, tab) or nil
  -- A placed command stands at one prompt: once the shell says that prompt
  -- is over (the command runs, or a new prompt came), the hint is over too,
  -- whenever the display comes to say so.
  local placed = global('placed')
  if target and gentle then
    local at = global('status_at')[pane_key(target)] or ''
    local mark = session.ask.text .. '\n' .. tostring(target)
    if placed[key .. '_mark'] ~= mark then
      placed[key .. '_mark'] = mark
      placed[key .. '_at'] = at
    elseif placed[key .. '_at'] ~= at then
      target, text = nil, nil
    end
  elseif not (session and session.ask and session.ask.kind == 'placed') then
    placed[key .. '_mark'] = ''
  end
  local want = target and (tostring(target) .. ' ' .. text) or ''
  local have = shown[key] or ''
  if have == want then
    return
  end
  local old = tonumber(have:match('^(%d+) '))
  if old and old ~= target then
    pcall(n.hint, old, nil)
  end
  if target then
    pcall(n.hint, target, text, gentle, did)
  end
  shown[key] = want
end

----------------------------------------------------------------------------
-- The session bar and the tab mark

local function update_status(window, pane)
  if M.old_config and not global('told').old_config then
    global('told').old_config = true
    say(window, pane, string.format(core.messages.old_config, M.old_config, core.new_config_path(M.old_config)))
  end
  -- the active pane, or its directory, may have changed: its settings apply,
  -- and what stands in it is what its display says
  follow(pane)
  sync_hint(window, pane)
  sweep_contexts()
  -- a question whose display ended before it took it comes back here
  local back = global('give_back')
  local key = pane_key(pane:pane_id())
  local text = back[key]
  if type(text) == 'string' and text ~= '' then
    local why = back[key .. '_why']
    why = type(why) == 'string' and why ~= '' and (core.messages.given_back .. ': ' .. why) or core.messages.display_gone
    if give_back(window, pane, text, back[key .. '_screen'] == true, why) then
      back[key], back[key .. '_why'], back[key .. '_screen'] = nil, nil, nil
    end
  end
  if not opts.session_bar then
    return
  end
  local shown = global('bar')
  local key = 'w' .. tostring(window:window_id())
  local session = own_session(pane)
  if not session then
    local _, of_display = display_of(pane)
    session = of_display
  end
  local items = core.bar_items(session, opts.bar.fields, M.is_private(pane:pane_id()), not M.is_on('ai', pane))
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
  -- a pane counts as waiting for the person only when it is a display the
  -- layer started, or the CLI itself is the program in front of it
  local cli, real
  local function trusted(p)
    if global('display_args')['d' .. tostring(p.pane_id)] ~= nil then
      return true
    end
    if cli == nil then
      cli = M.find_cli() or false
      real = cli and real_path(cli) or nil
    end
    local ok, name = pcall(function()
      return p.foreground_process_name
    end)
    return cli ~= false and ok and core.is_engine(name, cli, real)
  end
  return core.tab_title(
    tab,
    { max_width = max_width, show_index = show_index, zero_based = zero_based, trusted = trusted }
  )
end

----------------------------------------------------------------------------
-- Keys that LLeMbas IDE has too

-- Is LLeMbas IDE the program in front of this pane? By its own word only (the
-- user variable it sets when it starts and empties when it leaves), never by
-- the name of a process; and not once the pane's shell has shown a prompt
-- since.
function M.ide_pane(pane)
  if not opts.ide_keys or not pane then
    return false
  end
  local ok, vars = pcall(function()
    return pane:get_user_vars()
  end)
  if not ok or not core.ide_in_front(vars) then
    return false
  end
  return global('ide_gone')[pane_key(pane:pane_id())] ~= true
end

-- The key is LLeMbas IDE's when it is in front: it is sent on to the pane, as
-- the bytes a program that reads the keyboard protocol knows the chord by,
-- and the terminal does nothing of its own. Returns true when it was sent.
local function hand_over(pane, k)
  if type(k) ~= 'table' or not M.ide_pane(pane) then
    return false
  end
  local bytes = core.ide_key_bytes(k.key, k.mods)
  if not bytes then
    return false
  end
  pane:send_text(bytes)
  return true
end

-- An action of the terminal itself, from { name, argument }: one that takes
-- nothing is given by its name alone.
local function terminal_action(default)
  if default[2] == nil then
    return act[default[1]]
  end
  return act[default[1]](default[2])
end

local PALETTE = {
  { 'LLeMbas: ask the model', 'ask', 'md_comment_question_outline' },
  { 'LLeMbas: ask about this screen', 'ask_screen', 'md_monitor_eye' },
  { 'LLeMbas: open the CLI', 'cli', 'md_console' },
  { 'LLeMbas: approve (allow once)', 'approve', 'md_check' },
  { 'LLeMbas: approve always', 'always', 'md_check_all' },
  { 'LLeMbas: deny', 'deny', 'md_close' },
  { 'LLeMbas: stop the turn', 'stop', 'md_stop' },
  { 'LLeMbas: new conversation', 'new', 'md_plus_box_outline' },
  { 'LLeMbas: show/hide the display', 'display', 'md_dock_right' },
  { 'LLeMbas: private pane on/off', 'private', 'md_eye_off_outline' },
  { 'LLeMbas: settings', 'settings', 'md_tune' },
  { 'LLeMbas: autocomplete status', 'ac_status', 'md_stethoscope' },
  { 'LLeMbas: clear command history', 'clear_history', 'md_delete_outline' },
  { 'LLeMbas: log in', 'login', 'md_login' },
  { 'LLeMbas: open LLeMbas IDE here', 'ide', 'md_code_braces' },
  { 'LLeMbas: set up (CLI and IDE)', 'setup', 'md_download' },
}

-- What the person sets is in the palette twice: kept for this directory
-- ("here"), or for this machine ("everywhere"). Its key, where it has one,
-- keeps it where this directory's settings already are.
local PALETTE_LEVELLED = {
  { 'LLeMbas: AI on/off', 'ai', 'md_power' },
  { 'LLeMbas: AI autocomplete on/off', 'autocomplete', 'md_auto_fix' },
  { 'LLeMbas: suggestions on/off', 'suggestions', 'md_format_text' },
  { 'LLeMbas: syntax highlighting on/off', 'highlight', 'md_palette_outline' },
  { 'LLeMbas: choose chat model', 'model', 'md_brain' },
  { 'LLeMbas: choose autocomplete model', 'ac_model', 'md_brain' },
  { 'LLeMbas: choose mode', 'mode', 'md_shield_check_outline' },
  { 'LLeMbas: display width', 'width', 'md_arrow_expand_horizontal' },
}

local function palette()
  local entries = {}
  for _, e in ipairs(PALETTE) do
    entries[#entries + 1] = { brief = e[1], action = act.EmitEvent(EV[e[2]]), icon = e[3] }
  end
  for _, e in ipairs(PALETTE_LEVELLED) do
    entries[#entries + 1] = { brief = e[1] .. ' — here', action = act.EmitEvent(EV[e[2] .. '_here']), icon = e[3] }
    entries[#entries + 1] =
      { brief = e[1] .. ' — everywhere', action = act.EmitEvent(EV[e[2] .. '_everywhere']), icon = e[3] }
  end
  return entries
end

----------------------------------------------------------------------------

local function register_events()
  if registered then
    return
  end
  registered = true

  -- Every key and palette entry of LLeMbas goes through this: from the first
  -- of them on, the settings the person chose are read and followed.
  -- `own_order`: the handler follows the settings itself, after it has done
  -- what must not wait for a process (the ask line opens at once; an answer
  -- goes to what was asked when the key was pressed).
  local run = {}
  local function on(event, handler, own_order)
    run[event] = function(window, pane, ...)
      global('settings_now').awake = true
      if own_order then
        return handler(window, pane, ...)
      end
      follow(pane)
      return handler(window, pane, ...)
    end
    wezterm.on(event, run[event])
  end
  -- An event, and the same kept for this directory or for this machine.
  local function on_levels(name, make)
    on(EV[name], make(nil))
    for level in pairs(LEVELS) do
      on(EV[name .. '_' .. level], make(level))
    end
  end

  on(EV.ask, ask_key(EV.ask_line, 'Ask LLeMbas. It is given the last commands of this pane and their output.', false), true)
  on(EV.ask_screen, ask_key(EV.ask_screen_line, 'Ask LLeMbas about what is on this screen.', true), true)
  on(EV.ask_line, function(window, pane, line)
    ask(window, pane, line, false)
  end)
  on(EV.ask_screen_line, function(window, pane, line)
    ask(window, pane, line, true)
  end)
  on(EV.cli, open_cli)
  on(EV.approve, answer 'approve', true)
  on(EV.always, answer 'always', true)
  on(EV.deny, answer 'deny', true)
  on(EV.stop, stop, true)
  on(EV.new, new_conversation)
  on(EV.display, toggle_display)
  for _, name in ipairs { 'ai', 'suggestions', 'highlight', 'autocomplete' } do
    on_levels(name, function(level)
      return switch(name, level)
    end)
  end
  local function pick_event(name, level)
    return EV[name .. '_pick' .. (level and ('_' .. level) or '')]
  end
  on_levels('model', function(level)
    return choose_model('main', pick_event('model', level), level_title('LLeMbas: chat model', level))
  end)
  on_levels('model_pick', function(level)
    return model_picked('main', level)
  end)
  on_levels('ac_model', function(level)
    return choose_model('autocomplete', pick_event('ac_model', level), level_title('LLeMbas: autocomplete model', level))
  end)
  on_levels('ac_model_pick', function(level)
    return model_picked('autocomplete', level)
  end)
  on_levels('mode', function(level)
    return choose_mode(pick_event('mode', level), level)
  end)
  on_levels('mode_pick', mode_picked)
  on_levels('width', function(level)
    return choose_width(pick_event('width', level), level)
  end)
  on_levels('width_pick', width_picked)
  on(EV.settings, show_settings)
  on(EV.settings_pick, settings_picked)
  on(EV.ac_status, autocomplete_status)
  on(EV.private, toggle_private)
  on(EV.clear_history, clear_history)
  on(EV.login, login)
  on(EV.ide, open_ide)
  on(EV.setup, setup)
  wezterm.on(EV.dismiss, function() end)

  -- The mode key: ours on the ask line only. Anywhere else it is what the
  -- terminal had on that chord (the next tab), and nothing of LLeMbas wakes.
  run[EV.mode_next] = function(window, pane)
    if mode_next(window, pane) then
      return
    end
    local k = opts.keys.mode_next
    local default = k and core.IDE_TERMINAL_KEYS[core.chord(k.key, k.mods) or '']
    if default then
      window:perform_action(terminal_action(default), pane)
    end
  end
  wezterm.on(EV.mode_next, run[EV.mode_next])
  -- The terminal's own command palette, on a chord that is never handed on.
  run[EV.palette] = function(window, pane)
    window:perform_action(act.ActivateCommandPalette, pane)
  end
  wezterm.on(EV.palette, run[EV.palette])

  -- A key whose chord LLeMbas IDE has too: the IDE's while it is in front of
  -- the pane, else the layer's own event. (The ask line is never LLeMbas
  -- IDE's: the mode key there stays ours.)
  for _, name in ipairs(M.KEYS) do
    wezterm.on(EV[name] .. KEY_SUFFIX, function(window, pane)
      if not (name == 'mode_next' and asking(pane)) and hand_over(pane, opts.keys[name]) then
        return
      end
      local handler = run[EV[name]]
      if handler then
        return handler(window, pane)
      end
    end)
  end
  -- A chord of the family that only the terminal itself has (its command
  -- palette): the IDE's while it is in front, else what the terminal does.
  for chord, default in pairs(core.IDE_TERMINAL_KEYS) do
    wezterm.on(core.pass_event(chord), function(window, pane)
      local mods, key = chord:match('^(.*)%+([^+]+)$')
      if hand_over(pane, { key = key, mods = mods }) then
        return
      end
      window:perform_action(terminal_action(default), pane)
    end)
  end

  wezterm.on('user-var-changed', function(window, pane, name, value)
    if name == 'lembas_state' or name == 'lembas_ask' then
      -- Any program can set these in any pane. They count only from the pane
      -- the layer started as the display of its tab; from any other pane
      -- they are not looked at, and nothing follows from them.
      if not is_display(pane) then
        return
      end
      if name == 'lembas_ask' then
        note_ask(pane, value)
      end
      if name == 'lembas_state' and value == 'idle' then
        deliver_pending(window, pane)
      end
      -- The display asks, or no longer does: said where the person is, with
      -- the keys that answer, for as long as it waits.
      sync_hint(window, pane)
    elseif name == core.STATUS_VAR then
      status_changed(window, pane, value)
    elseif name == core.IDE_VAR then
      -- the editor spoke: it is in front (or has left) by its own word again
      global('ide_gone')[pane_key(pane:pane_id())] = false
    end
  end)

  wezterm.on('update-status', update_status)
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
  'ac_model',
  'mode',
  'mode_next',
  'private',
  'ide',
  'palette',
}
M.KEYS = KEYS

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
  local taken = {}
  for _, name in ipairs(KEYS) do
    local k = opts.keys[name]
    if k then
      local event = EV[name]
      -- a chord LLeMbas IDE has too goes through the event that decides whose
      -- the key is; so does the mode key, which is ours on the ask line only
      if (opts.ide_keys and core.is_ide_chord(k.key, k.mods)) or name == 'mode_next' then
        event = event .. KEY_SUFFIX
      end
      keys[#keys + 1] = { key = k.key, mods = k.mods, action = act.EmitEvent(event) }
      taken[core.chord(k.key, k.mods) or ''] = true
    end
  end
  if opts.ide_keys then
    -- chords of the family that the terminal itself acts on and no key of the
    -- layer has: bound so that they, too, go to LLeMbas IDE while it is in front
    local chords = {}
    for chord in pairs(core.IDE_TERMINAL_KEYS) do
      chords[#chords + 1] = chord
    end
    table.sort(chords)
    for _, chord in ipairs(chords) do
      if not taken[chord] then
        local mods, key = chord:match('^(.*)%+([^+]+)$')
        if #key > 1 then
          key = key:sub(1, 1) .. key:sub(2):lower()
        end
        keys[#keys + 1] = { key = key, mods = mods, action = act.EmitEvent(core.pass_event(chord)) }
      end
    end
  end
  config.keys = keys

  -- A program that asks for the kitty keyboard protocol gets it, unless the
  -- person's own configuration has said either way.
  if opts.kitty_keyboard and config.enable_kitty_keyboard == nil then
    config.enable_kitty_keyboard = true
  end

  -- A configuration file still under the terminal's earlier name: said once.
  local file = wezterm.config_file
  if core.is_old_config(file) then
    M.old_config = file
    wezterm.log_warn('LLeMbas: ' .. string.format(core.messages.old_config, file, core.new_config_path(file)))
  end

  -- Every pane is told where the status records of this terminal are, so that
  -- the shell integration and LLeMbas agree on it: always this terminal's
  -- own, whatever was inherited or set elsewhere (two terminals number their
  -- panes alike).
  local dir = status_dir()
  if dir then
    local env = config.set_environment_variables or {}
    if env.LLEMBAS_TERM_STATUS_DIR ~= nil and env.LLEMBAS_TERM_STATUS_DIR ~= dir then
      wezterm.log_warn('llembas: set_environment_variables.LLEMBAS_TERM_STATUS_DIR is the terminal\'s own; ' .. dir .. ' is used')
    end
    env.LLEMBAS_TERM_STATUS_DIR = dir
    config.set_environment_variables = env
  end

  push_native()
  register_events()
  return config
end

return M
