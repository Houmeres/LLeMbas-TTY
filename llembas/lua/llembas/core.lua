-- LLeMbas TERM: the pure half of the LLeMbas layer.
--
-- Nothing in this file touches the terminal, the file system or a process:
-- every function takes plain values and returns plain values, so that all of
-- it can be tested without a terminal (llembas/tests/run.lua).
--
-- Written in the subset that Lua 5.1 (LuaJIT) and Lua 5.4 share: the terminal
-- embeds 5.4, the tests also run under LuaJIT.

local M = {}

-- The context file's version: 1, or 2 (`host` and `blocks[].seq`) for an
-- engine that says it reads it (M.CAP.context2).
M.CONTEXT_VERSION = 1
M.CONTEXT_VERSION_2 = 2

-- What the terminal needs of the CLI, by the names the CLI gives
-- its own parts (`lembas --version --json` -> capabilities). See M.cli_info.
-- Contract 4 is the one that knows this terminal by its name: LLEMBAS_TERM in
-- a pane's environment, the status directory `llembas-term`, the record
-- `llembas-term-status=1`. An engine of an older contract does not recognise
-- the terminal at all, so nothing of the engine is used below it.
M.CONTRACT = 4
M.CAP = {
  display = 'terminal_surface', -- `lembas terminal`, the display
  models = 'terminal_models', -- `lembas terminal models`
  settings = 'terminal_settings', -- `lembas terminal settings`: what the person chose, remembered
  placed = 'terminal_placed', -- manual mode: a command placed at the prompt, not entered
  context2 = 'terminal_context_2', -- context files of version 2 (host, blocks[].seq)
}
-- The contract a part came with, where that is later than M.CONTRACT (none
-- is today: the settings and placing came with 3, the names with 4).
M.CAP_CONTRACT = {}

M.LIMITS = {
  max_blocks = 20, -- the most command blocks a context may carry
  total_bytes = 256 * 1024, -- the context file stays under this
  stale_seconds = 600, -- context files older than this are swept
  value_chars = 64, -- one value in the session bar
  title_chars = 80,
  question_bytes = 16 * 1024,
  status_bytes = 4096, -- a pane's status record
  status_value_chars = 1024,
  model_ref_chars = 128,
}

M.STATES = {
  idle = 'idle',
  waiting = 'waiting',
  thinking = 'thinking',
  tools = 'tools',
  writing = 'writing',
  asking = 'needs you',
}

M.BAR_FIELDS = {
  session = true,
  title = true,
  model = true,
  mode = true,
  effort = true,
  state = true,
  context = true,
  tokens = true,
  spend = true,
}

M.MODES = { manual = true, auto = true }

-- What a colour may be drawn with by default: a number of the colour scheme's
-- palette (0-15 are the ANSI colours), so that every colour follows the theme.
M.COLORS = {
  prefix = 6, -- the ask line's own prefix
  ghost = 8, -- a suggestion after the cursor
  notice = 3, -- a word from the terminal at the cursor's row
  command = 2, -- a command that exists
  unknown = false, -- a command that is not found: left alone (the terminal does not
  -- know the shell's aliases and functions); give it a colour to mark such words
  option = false, -- false: left as the shell drew it
  string = 3,
  variable = 6,
  operator = 5,
  comment = 8,
  path = 4, -- a path that exists
}

-- What the layer does when nothing is said. A person's own configuration
-- passes a table of the same shape to apply(); only what it names changes.
function M.defaults()
  local colors = {}
  for k, v in pairs(M.COLORS) do
    colors[k] = v
  end
  return {
    enabled = true,
    -- AI features on or off when the terminal starts. Off: no LLeMbas key that
    -- reaches the engine does anything, nothing of a pane is read and nothing
    -- leaves the machine; the one process of the engine still started is the
    -- one that keeps the AI switch itself when you press it (README, *AI on
    -- and off*). On: still nothing until a key.
    ai = true,
    -- Path of the LLeMbas CLI. nil: `lembas` on PATH, then in ~/.local/bin
    -- (where its installer puts it). The terminal carries no copy of its own.
    cli = nil,
    -- Path of LLeMbas IDE's launcher. nil: `llembas-ide` on PATH, then in ~/.local/bin.
    ide = nil,
    session_bar = true,
    tab_marker = true,
    palette = true,
    bar = {
      fields = { 'model', 'mode', 'state', 'context' },
    },
    keys = {
      ask = { key = 'A', mods = 'CTRL|SHIFT' },
      cli = { key = 'S', mods = 'CTRL|SHIFT' },
      ai = { key = 'I', mods = 'CTRL|SHIFT' },
      approve = { key = 'Y', mods = 'CTRL|SHIFT' },
      deny = { key = 'J', mods = 'CTRL|SHIFT' },
      stop = { key = 'G', mods = 'CTRL|SHIFT' },
      display = { key = 'D', mods = 'CTRL|SHIFT' },
      private = { key = 'H', mods = 'CTRL|SHIFT' },
      ide = { key = 'E', mods = 'CTRL|SHIFT' },
      model = { key = 'M', mods = 'CTRL|SHIFT' }, -- the list of chat models
      -- the list of autocomplete models. A small letter: the terminal reads a capital as
      -- the key with Shift, which this chord does not have
      ac_model = { key = 'm', mods = 'CTRL|ALT' },
      -- On the ask line: the other mode (manual, auto). Anywhere else the key does what it
      -- did before (Ctrl+Tab: the next tab).
      mode_next = { key = 'Tab', mods = 'CTRL' },
      -- The terminal's command palette once more: Ctrl+Shift+P is handed to LLeMbas IDE
      -- while it is the program in front, and this one never is.
      palette = { key = 'P', mods = 'CTRL|SHIFT|ALT' },
      -- in the command palette only, until given a key:
      ask_screen = false,
      always = false,
      new = false,
      mode = false,
    },
    -- LLeMbas IDE has the same keys. While it is the program in front of a pane (it says so
    -- itself: the user variable llembas_ide=1), the keys both have go to it, not to the
    -- terminal. false: the terminal keeps its keys everywhere.
    ide_keys = true,
    -- Honour the kitty keyboard protocol for a program that asks for it (the configuration's
    -- enable_kitty_keyboard, unless your own file sets it): such a program can then tell
    -- Ctrl+Shift+A from Ctrl+A. A program that does not ask gets its keys as before.
    kitty_keyboard = true,
    -- The display: the pane on the right in which LLeMbas answers.
    display = {
      width = 0.33, -- of the pane it is opened beside
    },
    -- The mode a display starts in: 'manual' (every command asked) or 'auto'.
    mode = 'manual',
    context = {
      enabled = true,
      blocks = 5,
      output_lines = 200,
      output_bytes = 16 * 1024,
      screen_lines = 200,
      alt_screen = false,
    },
    -- Drawn by the terminal on the shell's input line (needs the shell integration):
    suggestions = true, -- the rest of the line from your own command history, dimmed
    highlight = true, -- the command line in colours
    -- AI: the rest of the line from LLeMbas, when the history has none, drawn by the
    -- terminal like every suggestion.
    autocomplete = false,
    -- How long LLeMbas is given for the rest of a line, in milliseconds (500 to 30000). The
    -- first request after autocomplete is switched on or its model changes is given 20000
    -- at least: a model on your own machine may have to be loaded for its first answer.
    autocomplete_timeout_ms = 8000,
    -- The terminal's own history of commands it saw run, for the suggestions.
    history = {
      enabled = true,
      max = 5000,
    },
    colors = colors,
  }
end

----------------------------------------------------------------------------
-- Text that came from somewhere else

local function is_cont(b)
  return b ~= nil and b >= 0x80 and b <= 0xBF
end

-- The length in bytes of the well-formed UTF-8 sequence at i, or nil.
local function utf8_len_at(s, i)
  local b = s:byte(i)
  if b < 0x80 then
    return 1
  end
  local b2, b3, b4 = s:byte(i + 1, i + 3)
  if b >= 0xC2 and b <= 0xDF then
    if is_cont(b2) then
      return 2
    end
  elseif b >= 0xE0 and b <= 0xEF then
    if is_cont(b2) and is_cont(b3) then
      if b == 0xE0 and b2 < 0xA0 then
        return nil -- overlong
      end
      if b == 0xED and b2 > 0x9F then
        return nil -- surrogate
      end
      return 3
    end
  elseif b >= 0xF0 and b <= 0xF4 then
    if is_cont(b2) and is_cont(b3) and is_cont(b4) then
      if b == 0xF0 and b2 < 0x90 then
        return nil -- overlong
      end
      if b == 0xF4 and b2 > 0x8F then
        return nil -- beyond U+10FFFF
      end
      return 4
    end
  end
  return nil
end

local REPLACEMENT = '\239\191\189' -- U+FFFD

-- Clean text for the eye or for a file.
--   keep_newlines: keep \n and \t (multi-line text); otherwise every control
--                  character goes and the result is one line.
-- Always: C0 and C1 control characters and DEL are removed (so no escape
-- sequence survives), bytes that are not UTF-8 become U+FFFD.
function M.clean(text, keep_newlines)
  if type(text) ~= 'string' then
    return ''
  end
  local out = {}
  local n = 0
  local i = 1
  local len = #text
  while i <= len do
    local b = text:byte(i)
    if b < 0x20 or b == 0x7F then
      if keep_newlines and (b == 0x0A or b == 0x09) then
        n = n + 1
        out[n] = string.char(b)
      elseif not keep_newlines and (b == 0x0A or b == 0x09 or b == 0x0D) then
        -- a line break in one-line text reads as a space
        n = n + 1
        out[n] = ' '
      end
      i = i + 1
    else
      local l = utf8_len_at(text, i)
      if not l then
        n = n + 1
        out[n] = REPLACEMENT
        i = i + 1
      elseif l == 2 and b == 0xC2 and text:byte(i + 1) <= 0x9F then
        -- C1 control characters (U+0080..U+009F), among them the 8-bit CSI and OSC
        i = i + 2
      else
        n = n + 1
        out[n] = text:sub(i, i + l - 1)
        i = i + l
      end
    end
  end
  return table.concat(out)
end

-- Cut text to at most max characters (not bytes), never inside a character.
-- Expects clean UTF-8 (M.clean's result).
function M.cap_chars(text, max)
  local i = 1
  local len = #text
  local count = 0
  while i <= len do
    if count == max then
      return text:sub(1, i - 1) .. '…'
    end
    local l = utf8_len_at(text, i) or 1
    i = i + l
    count = count + 1
  end
  return text
end

-- Is this code point one that is drawn as nothing, or that changes how its
-- neighbours are drawn (zero-width, bidirectional controls, variation
-- selectors, tags)? What a pane said is shown without them: text that reads
-- one way and is another must not stand in a notice.
function M.is_invisible(cp)
  return cp == 0xAD
    or cp == 0x34F
    or cp == 0x61C
    or (cp >= 0x115F and cp <= 0x1160)
    or (cp >= 0x17B4 and cp <= 0x17B5)
    or (cp >= 0x180B and cp <= 0x180F)
    or (cp >= 0x200B and cp <= 0x200F)
    or (cp >= 0x2028 and cp <= 0x202E)
    or (cp >= 0x2060 and cp <= 0x206F)
    or cp == 0x3164
    or (cp >= 0xFE00 and cp <= 0xFE0F)
    or cp == 0xFEFF
    or cp == 0xFFA0
    or (cp >= 0xFFF9 and cp <= 0xFFFB)
    or (cp >= 0x1BCA0 and cp <= 0x1BCA3)
    or (cp >= 0x1D173 and cp <= 0x1D17A)
    or (cp >= 0xE0000 and cp <= 0xE0FFF)
end

-- Clean UTF-8 (M.clean's result) without the characters of M.is_invisible.
function M.visible(text)
  if not text:find('[\194\205\216\225\226\227\239\240\243]') then
    return text
  end
  local out = {}
  local n = 0
  local i = 1
  local len = #text
  while i <= len do
    local b = text:byte(i)
    local l = utf8_len_at(text, i) or 1
    local cp = b
    if l == 2 then
      cp = (b % 0x20) * 0x40 + (text:byte(i + 1) % 0x40)
    elseif l == 3 then
      cp = (b % 0x10) * 0x1000 + (text:byte(i + 1) % 0x40) * 0x40 + (text:byte(i + 2) % 0x40)
    elseif l == 4 then
      cp = (b % 0x08) * 0x40000
        + (text:byte(i + 1) % 0x40) * 0x1000
        + (text:byte(i + 2) % 0x40) * 0x40
        + (text:byte(i + 3) % 0x40)
    end
    if not M.is_invisible(cp) then
      n = n + 1
      out[n] = text:sub(i, i + l - 1)
    end
    i = i + l
  end
  return table.concat(out)
end

-- A value shown on one line: cleaned, nothing invisible in it, trimmed, capped.
function M.one_line(text, max)
  local s = M.visible(M.clean(text, false))
  s = s:gsub('^%s+', ''):gsub('%s+$', '')
  return M.cap_chars(s, max or M.LIMITS.value_chars)
end

-- The end of text: at most max_lines lines and max_bytes bytes, cut at a line
-- start when one is there, and never inside a character.
function M.tail(text, max_lines, max_bytes)
  local s = text
  if max_bytes and #s > max_bytes then
    local from = #s - max_bytes + 1
    -- do not start inside a UTF-8 character
    while from <= #s and is_cont(s:byte(from)) do
      from = from + 1
    end
    s = s:sub(from)
    local nl = s:find('\n', 1, true)
    if nl and nl < #s then
      s = s:sub(nl + 1)
    end
  end
  if max_lines then
    local pos = #s
    -- a final newline does not count as an empty last line
    if pos > 0 and s:byte(pos) == 0x0A then
      pos = pos - 1
    end
    local lines = 0
    while pos > 0 do
      if s:byte(pos) == 0x0A then
        lines = lines + 1
        if lines == max_lines then
          s = s:sub(pos + 1)
          break
        end
      end
      pos = pos - 1
    end
  end
  return s
end

----------------------------------------------------------------------------
-- JSON, written here so that the file is the same whatever the terminal's
-- own encoder does with key order, nil and invalid text.

M.null = setmetatable({}, {
  __tostring = function()
    return 'null'
  end,
})

local JSON_ESCAPES = {
  ['"'] = '\\"',
  ['\\'] = '\\\\',
  ['\n'] = '\\n',
  ['\r'] = '\\r',
  ['\t'] = '\\t',
}

local function json_string(s)
  s = M.clean(s, true)
  s = s:gsub('[%c"\\\127]', function(c)
    return JSON_ESCAPES[c] or string.format('\\u%04x', c:byte())
  end)
  return '"' .. s .. '"'
end

local function json_number(v)
  if v ~= v or v == math.huge or v == -math.huge then
    return 'null'
  end
  if v == math.floor(v) and v > -1e15 and v < 1e15 then
    return string.format('%d', v)
  end
  return string.format('%.14g', v)
end

-- encode(value, key_order): tables with a [1] are arrays, M.array() marks an
-- empty array, other tables are objects whose keys are written in key_order
-- first (when given) and then alphabetically.
local ARRAY = {}

function M.array(t)
  return setmetatable(t or {}, ARRAY)
end

local function json_value(v, order, depth)
  if depth > 16 then
    error('json: nested too deeply')
  end
  local t = type(v)
  if v == nil or v == M.null then
    return 'null'
  elseif t == 'boolean' then
    return v and 'true' or 'false'
  elseif t == 'number' then
    return json_number(v)
  elseif t == 'string' then
    return json_string(v)
  elseif t == 'table' then
    if getmetatable(v) == ARRAY or v[1] ~= nil then
      local parts = {}
      for i = 1, #v do
        parts[i] = json_value(v[i], order, depth + 1)
      end
      return '[' .. table.concat(parts, ',') .. ']'
    end
    local keys = {}
    local seen = {}
    if order then
      for _, k in ipairs(order) do
        if v[k] ~= nil then
          keys[#keys + 1] = k
          seen[k] = true
        end
      end
    end
    local rest = {}
    for k in pairs(v) do
      if type(k) == 'string' and not seen[k] then
        rest[#rest + 1] = k
      end
    end
    table.sort(rest)
    for _, k in ipairs(rest) do
      keys[#keys + 1] = k
    end
    local parts = {}
    for i, k in ipairs(keys) do
      parts[i] = json_string(k) .. ':' .. json_value(v[k], order, depth + 1)
    end
    return '{' .. table.concat(parts, ',') .. '}'
  end
  error('json: cannot encode a ' .. t)
end

function M.json_encode(value, key_order)
  return json_value(value, key_order, 0)
end

----------------------------------------------------------------------------
-- Options

local function is_array(t)
  return type(t) == 'table' and (t[1] ~= nil or next(t) == nil)
end

local function merge_into(base, over, path, warnings)
  for k, v in pairs(over) do
    local where = path .. tostring(k)
    local d = base[k]
    if d == nil and not (path == '' and (k == 'cli' or k == 'ide')) then
      warnings[#warnings + 1] = where .. ': not an option of the LLeMbas layer'
    elseif path == 'colors.' then
      -- checked as a whole afterwards (M.options)
      base[k] = v
    elseif path == '' and k == 'autocomplete' and v == 'shell' then
      -- the shell's own autocomplete is gone: it could not see a private pane
      -- or the AI switch. The terminal draws the AI's suggestion itself.
      warnings[#warnings + 1] = where
        .. ": 'shell' is no longer an option (the terminal draws the AI's suggestion itself): set true or false"
    elseif path == 'keys.' then
      -- a key: false turns it off, a table { key =, mods = } sets it
      if v == false then
        base[k] = false
      elseif type(v) == 'table' and type(v.key) == 'string' and v.key ~= '' then
        base[k] = { key = v.key, mods = type(v.mods) == 'string' and v.mods or 'NONE' }
      else
        warnings[#warnings + 1] = where .. ': expected false or { key = …, mods = … }'
      end
    elseif type(d) == 'table' and not is_array(d) then
      if type(v) == 'table' then
        merge_into(d, v, where .. '.', warnings)
      else
        warnings[#warnings + 1] = where .. ': expected a table'
      end
    elseif d ~= nil and type(v) ~= type(d) then
      warnings[#warnings + 1] = where .. ': expected a ' .. type(d) .. ', got a ' .. type(v)
    else
      base[k] = v
    end
  end
end

local function clamp(v, lo, hi, fallback)
  if type(v) ~= 'number' or v ~= v then
    return fallback
  end
  if v < lo then
    return lo
  end
  if v > hi then
    return hi
  end
  return v
end

-- A colour of the layer: a number of the palette, '#rrggbb', or false for none.
function M.is_color(v)
  if v == false then
    return true
  end
  if type(v) == 'number' then
    return v == math.floor(v) and v >= 0 and v <= 255
  end
  return type(v) == 'string' and v:match('^#%x%x%x%x%x%x$') ~= nil
end

-- options(user) -> the effective options, and a list of what was wrong with
-- what the person passed (never an error: a typo must not take the terminal's
-- configuration down).
function M.options(user)
  local o = M.defaults()
  local warnings = {}
  if user ~= nil and type(user) ~= 'table' then
    warnings[1] = 'options: expected a table'
  elseif user then
    merge_into(o, user, '', warnings)
  end

  local d = M.defaults()
  local c = o.context
  c.blocks = math.floor(clamp(c.blocks, 0, M.LIMITS.max_blocks, d.context.blocks))
  c.output_lines = math.floor(clamp(c.output_lines, 1, 5000, d.context.output_lines))
  c.output_bytes = math.floor(clamp(c.output_bytes, 256, 64 * 1024, d.context.output_bytes))
  c.screen_lines = math.floor(clamp(c.screen_lines, 1, 1000, d.context.screen_lines))

  local width = o.display.width
  if type(width) ~= 'number' or width ~= width or width <= 0 or width >= 1 then
    if width ~= d.display.width then
      warnings[#warnings + 1] = 'display.width: expected a part of the pane, more than 0 and less than 1'
    end
    width = d.display.width
  end
  o.display.width = clamp(width, 0.15, 0.8, d.display.width)
  if not M.MODES[o.mode] then
    warnings[#warnings + 1] = "mode: expected 'manual' or 'auto'"
    o.mode = d.mode
  end
  o.history.max = math.floor(clamp(o.history.max, 0, 100000, d.history.max))
  o.autocomplete_timeout_ms = math.floor(clamp(o.autocomplete_timeout_ms, 500, 30000, d.autocomplete_timeout_ms))
  for name, default in pairs(M.COLORS) do
    if not M.is_color(o.colors[name]) then
      warnings[#warnings + 1] = 'colors.' .. name .. ": expected a palette number 0-255, '#rrggbb' or false"
      o.colors[name] = default
    end
  end

  local fields = {}
  if type(o.bar.fields) == 'table' then
    for _, f in ipairs(o.bar.fields) do
      if M.BAR_FIELDS[f] then
        fields[#fields + 1] = f
      else
        warnings[#warnings + 1] = 'bar.fields: ' .. M.one_line(tostring(f), 32) .. ' is not a field'
      end
    end
  end
  o.bar.fields = fields

  if o.cli ~= nil and (type(o.cli) ~= 'string' or o.cli == '') then
    warnings[#warnings + 1] = 'cli: expected a path'
    o.cli = nil
  end
  if o.ide ~= nil and (type(o.ide) ~= 'string' or o.ide == '') then
    warnings[#warnings + 1] = 'ide: expected a path'
    o.ide = nil
  end
  return o, warnings
end

----------------------------------------------------------------------------
-- The session a pane publishes

-- session_from_vars(user_vars) -> nil when the pane says nothing of a
-- session, else a table of cleaned values. Everything in user_vars was
-- written by whatever runs in the pane: it is text, and only ever shown as
-- text. It never says which pane is the display or where anything is sent:
-- that is M.display_runs, by what the layer itself started.
function M.session_from_vars(vars)
  if type(vars) ~= 'table' then
    return nil
  end
  local function get(name, max)
    local v = vars[name]
    if type(v) ~= 'string' or v == '' then
      return nil
    end
    v = M.one_line(v, max)
    if v == '' then
      return nil
    end
    return v
  end
  local session = get('lembas_session')
  local state = get('lembas_state')
  if not session and not state then
    return nil
  end
  local s = {
    session = session,
    title = get('lembas_title', M.LIMITS.title_chars),
    model = get('lembas_model'),
    mode = get('lembas_mode', 16),
    effort = get('lembas_effort', 16),
    tokens = get('lembas_tokens', 24),
    spend = get('lembas_spend', 24),
  }
  if state and M.STATES[state] then
    s.state = state
  end
  -- The terminal's display says that it is one; the CLI's own interface does not.
  if get('lembas_surface', 16) == 'display' then
    s.display = true
  end
  s.ask = M.parse_ask(vars.lembas_ask)
  local ctx = get('lembas_context', 8)
  if ctx then
    local n = tonumber((ctx:gsub('%%$', '')))
    if n and n == n and n >= 0 and n <= 100 then
      s.context = math.floor(n + 0.5)
    end
  end
  return s
end

-- THE word the display's `lembas_ask` starts with while a command it placed at
-- the person's prompt waits for them, in one place.
M.PLACED_KIND = 'placed'

-- What the display asks of the person now, from its `lembas_ask` variable:
-- "<kind> <keys> <text>", as in "approval yn terminal_run: make test".
-- nil when nothing is asked (or the value is not that).
function M.parse_ask(value)
  if type(value) ~= 'string' or value == '' then
    return nil
  end
  local line = M.one_line(value, 200)
  -- A command placed at the person's prompt, which waits for them to run it,
  -- change it or dismiss it: "placed <the command>". It takes no key of ours.
  local placed = line == M.PLACED_KIND and '' or line:match('^' .. M.PLACED_KIND .. ' (.*)$')
  if placed then
    return { kind = 'placed', keys = '', text = placed }
  end
  -- the engine may number what it asks: "approval#7 yn …"; the number goes
  -- with the answer, so that an answer is given to what was shown and to
  -- nothing asked after it
  local kind, id, keys, text = line:match('^(%a+)#(%d+) (%S+) ?(.*)$')
  if not kind then
    kind, keys, text = line:match('^(%a+) (%S+) ?(.*)$')
  end
  if kind ~= 'approval' and kind ~= 'question' then
    return nil
  end
  if id and #id > 9 then
    id = nil
  end
  return { kind = kind, keys = keys, text = text, id = id, raw = line }
end

-- The session bar as a list of { text =, attention = } parts.
function M.bar_parts(session, fields, private, ai_off)
  local parts = {}
  if ai_off then
    return { { text = 'AI off', off = true } }
  end
  if session then
    for _, f in ipairs(fields) do
      local text
      if f == 'state' then
        text = session.state and M.STATES[session.state]
      elseif f == 'context' then
        text = session.context and string.format('ctx %d%%', session.context)
      else
        text = session[f]
      end
      if text then
        parts[#parts + 1] = { text = text, attention = (f == 'state' and session.state == 'asking') }
      end
    end
  end
  if private then
    parts[#parts + 1] = { text = 'private', private = true }
  end
  return parts
end

-- The same as items for the terminal's format function. Only Text items carry
-- text from the pane, and that text has no control character left in it.
function M.bar_items(session, fields, private, ai_off)
  local parts = M.bar_parts(session, fields, private, ai_off)
  if #parts == 0 then
    return nil
  end
  local items = { { Text = ' ' } }
  for i, p in ipairs(parts) do
    if i > 1 then
      items[#items + 1] = { Attribute = { Intensity = 'Half' } }
      items[#items + 1] = { Text = ' · ' }
      items[#items + 1] = 'ResetAttributes'
    end
    if p.attention then
      items[#items + 1] = { Attribute = { Intensity = 'Bold' } }
      items[#items + 1] = { Foreground = { AnsiColor = 'Yellow' } }
      items[#items + 1] = { Text = p.text }
      items[#items + 1] = 'ResetAttributes'
    elseif p.off then
      items[#items + 1] = { Attribute = { Intensity = 'Half' } }
      items[#items + 1] = { Text = p.text }
      items[#items + 1] = 'ResetAttributes'
    elseif p.private then
      items[#items + 1] = { Foreground = { AnsiColor = 'Fuchsia' } }
      items[#items + 1] = { Text = p.text }
      items[#items + 1] = 'ResetAttributes'
    else
      items[#items + 1] = { Text = p.text }
    end
  end
  items[#items + 1] = { Text = ' ' }
  return items
end

-- Does a pane of this tab wait for the person? Only a pane the terminal
-- knows to run LLeMbas counts (`trusted(pane)`, M.is_engine and the display
-- the layer started): any program can set the variable that says "asking".
function M.tab_needs_person(panes, trusted)
  if type(panes) ~= 'table' or type(trusted) ~= 'function' then
    return false
  end
  for _, p in ipairs(panes) do
    local s = M.session_from_vars(p.user_vars)
    if s and s.state == 'asking' and trusted(p) then
      return true
    end
  end
  return false
end

-- The title of a tab that waits for the person, or nil for "leave the tab to
-- the terminal". tab: { tab_index, tab_title, active_pane = { title }, panes }.
function M.tab_title(tab, opts)
  opts = opts or {}
  if type(tab) ~= 'table' or not M.tab_needs_person(tab.panes, opts.trusted) then
    return nil
  end
  local title = tab.tab_title
  if type(title) ~= 'string' or title == '' then
    title = tab.active_pane and tab.active_pane.title or ''
  end
  title = M.one_line(title, 200)
  if opts.show_index ~= false and type(tab.tab_index) == 'number' then
    local index = tab.tab_index + (opts.zero_based and 0 or 1)
    title = string.format('%d: %s', index, title)
  end
  local max = type(opts.max_width) == 'number' and opts.max_width or 16
  -- two cells for the mark, two for the padding
  local room = math.floor(max) - 4
  if room < 1 then
    room = 1
  end
  local cut = M.cap_chars(title, room)
  if cut ~= title then
    -- cap_chars added an ellipsis: make room for it
    cut = M.cap_chars(title, room > 1 and room - 1 or 1)
  end
  return {
    { Text = ' ' },
    { Attribute = { Intensity = 'Bold' } },
    { Foreground = { AnsiColor = 'Yellow' } },
    { Text = '● ' },
    'ResetAttributes',
    { Text = cut .. ' ' },
  }
end

-- THE trust rule, in one place: the terminal trusts only what it started.
--
-- The display of a tab is the pane the layer itself split and started the
-- engine in. Nothing a pane says of itself makes it a display: user
-- variables are set by whatever prints to a pane - a file shown with `cat`,
-- a line of a log, a host reached over SSH - and they stay when the program
-- that set them is gone. So what the layer writes anywhere (a question, the
-- path of a context file, an answer to an approval, a model or a mode) goes
-- to the pane it remembers by its id, and only while the program in front of
-- that pane is still the one the layer started there.

-- Is `exe` (the executable of a process, as the system names it) the LLeMbas
-- CLI the layer resolved? `cli` is the path the layer starts, `real` the
-- same with its links followed (or nil). A program that was replaced on disk
-- while it runs is named with " (deleted)" after its path: it is still the
-- program that was started.
function M.is_engine(exe, cli, real)
  if type(exe) ~= 'string' or exe == '' or type(cli) ~= 'string' or cli == '' then
    return false
  end
  local path = exe:gsub(' %(deleted%)$', '')
  return path == cli or (type(real) == 'string' and real ~= '' and path == real)
end

local function has_engine(info, cli, real, depth)
  if type(info) ~= 'table' or depth > 4 then
    return false
  end
  if M.is_engine(info.executable, cli, real) then
    return true
  end
  if type(info.children) == 'table' then
    for _, child in pairs(info.children) do
      if has_engine(child, cli, real, depth + 1) then
        return true
      end
    end
  end
  return false
end

-- Does the display the layer started still run in its pane?
--   info:    what the terminal says of the process in front of the pane
--            (pane:get_foreground_process_info()): { executable, argv,
--            children = { … } }, or nil when it cannot say
--   started: the command the layer started in that pane, word for word
--   cli, real: as for M.is_engine
-- true: the process in front is the engine itself, or the very command the
-- layer started (the shell that holds the pane, see M.held) with the engine
-- running under it. false: something else is in front, or the engine is
-- gone. nil: it cannot be known - and then nothing is sent.
function M.display_runs(info, started, cli, real)
  if type(info) ~= 'table' then
    return nil
  end
  if M.is_engine(info.executable, cli, real) then
    return true
  end
  if type(started) ~= 'table' or type(info.argv) ~= 'table' or #started == 0 or #info.argv ~= #started then
    return false
  end
  for i, word in ipairs(started) do
    if info.argv[i] ~= word then
      return false
    end
  end
  if type(info.children) ~= 'table' then
    return false
  end
  for _, child in pairs(info.children) do
    if has_engine(child, cli, real, 1) then
      return true
    end
  end
  return false
end

-- A command as one string for wezterm.GLOBAL (which keeps no lists), and back.
function M.join_args(args)
  return table.concat(args, '\31')
end

function M.split_args(text)
  local out = {}
  if type(text) ~= 'string' or text == '' then
    return out
  end
  for word in (text .. '\31'):gmatch('([^\31]*)\31') do
    out[#out + 1] = word
  end
  return out
end

-- The last line of a pane's text that says something, for the reason a
-- display gave when it could not start. It is what the engine printed: text.
function M.last_line(text)
  local last = ''
  if type(text) ~= 'string' then
    return last
  end
  -- colours and titles go whole, not only their first byte
  text = text:gsub('\27%[[%d;:?]*[%a@~]', ''):gsub('\27%][^\7\27]*\7?', '')
  for line in (M.clean(text, true) .. '\n'):gmatch('([^\n]*)\n') do
    if line:match('%S') then
      last = line
    end
  end
  return M.one_line(last, 160)
end

----------------------------------------------------------------------------
-- Terminal context

local SHELLS = {
  bash = true,
  zsh = true,
  fish = true,
  sh = true,
  dash = true,
  ksh = true,
  mksh = true,
  tcsh = true,
  csh = true,
  nu = true,
  elvish = true,
  xonsh = true,
  pwsh = true,
  powershell = true,
  cmd = true,
}

-- '/usr/bin/zsh' -> 'zsh'; nil when the program is not a shell.
function M.shell_name(path)
  if type(path) ~= 'string' then
    return nil
  end
  local base = path:match('([^/\\]+)$') or path
  base = base:gsub('%.[Ee][Xx][Ee]$', ''):gsub('^%-', ''):lower()
  if SHELLS[base] then
    return base
  end
  return nil
end

local function percent_decode(s)
  return (s:gsub('%%(%x%x)', function(h)
    return string.char(tonumber(h, 16))
  end))
end

-- The directory of a pane from what the terminal reports: a Url object with
-- a file_path, or a string 'file://host/path'. nil when it is not a local path.
function M.cwd_from(value)
  local t = type(value)
  if t == 'string' then
    local rest = value:match('^file://[^/]*(/.*)$')
    if rest then
      return M.clean(percent_decode(rest), false)
    end
    if value:sub(1, 1) == '/' then
      return M.clean(value, false)
    end
    return nil
  elseif t == 'table' or t == 'userdata' then
    local ok, scheme = pcall(function()
      return value.scheme
    end)
    if ok and scheme ~= nil and scheme ~= 'file' then
      return nil
    end
    local ok2, path = pcall(function()
      return value.file_path
    end)
    if ok2 and type(path) == 'string' and path ~= '' then
      return M.clean(path, false)
    end
  end
  return nil
end

----------------------------------------------------------------------------
-- Does a command line look as if it holds a secret?
--
-- The same rules, in the same order, as `llembas_line::secret` (Rust), which
-- keeps such a line from the AI's autocomplete and from the terminal's own
-- command history; here they keep it out of a context file. Both are held to
-- one table of cases, llembas/tests/secrets.txt. A line that looks so is
-- never sent anywhere: when in doubt, it does.

local function is_alnum(b)
  return b ~= nil and ((b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122))
end

local function is_digit(b)
  return b ~= nil and b >= 48 and b <= 57
end

local function is_space(b)
  return b == 32 or b == 9 or b == 10 or b == 13
end

-- [A-Za-z0-9_-]
local function is_word(b)
  return is_alnum(b) or b == 95 or b == 45
end

-- a byte of a name in the lowered line: [a-z0-9_.-]
local function is_name(b)
  return b ~= nil and ((b >= 97 and b <= 122) or (b >= 48 and b <= 57) or b == 95 or b == 46 or b == 45)
end

local function is_quote(b)
  return b == 34 or b == 39
end

-- { the beginning, the fewest characters after it }. Few where the
-- beginning itself is unmistakable: a key typed by hand is then known for
-- one after its first characters, before most of it stands on the line.
local SECRET_BEGINNINGS = {
  { 'sk-proj-', 1 },
  { 'sk-ant-', 1 },
  { 'sk-', 20 },
  { 'ghp_', 8 },
  { 'gho_', 8 },
  { 'ghu_', 8 },
  { 'ghs_', 8 },
  { 'ghr_', 8 },
  { 'github_pat_', 1 },
  { 'glpat-', 1 },
  { 'xoxb-', 4 },
  { 'xoxa-', 4 },
  { 'xoxp-', 4 },
  { 'xoxr-', 4 },
  { 'xoxs-', 4 },
}

-- 1. A key by its well-known beginning.
local function secret_beginning(line)
  for _, known in ipairs(SECRET_BEGINNINGS) do
    local from = 1
    while true do
      local i, j = line:find(known[1], from, true)
      if not i then
        break
      end
      if not is_alnum(line:byte(i - 1)) then
        local n = 0
        while is_word(line:byte(j + 1 + n)) do
          n = n + 1
        end
        if n >= known[2] then
          return true
        end
      end
      from = j + 1
    end
  end
  for _, prefix in ipairs { 'AKIA', 'ASIA' } do
    local from = 1
    while true do
      local i, j = line:find(prefix, from, true)
      if not i then
        break
      end
      if not is_alnum(line:byte(i - 1)) then
        local n = 0
        while true do
          local b = line:byte(j + 1 + n)
          if b ~= nil and ((b >= 65 and b <= 90) or is_digit(b)) then
            n = n + 1
          else
            break
          end
        end
        if n >= 16 then
          return true
        end
      end
      from = j + 1
    end
  end
  return line:find('-----BEGIN', 1, true) ~= nil and line:find('PRIVATE KEY', 1, true) ~= nil
end

-- 2. A header that carries a credential.
local function secret_header(line, lower)
  local i, j = lower:find('authorization:', 1, true)
  if i then
    local p = j + 1
    while lower:byte(p) == 32 do
      p = p + 1
    end
    -- past the scheme, when there is one: "Bearer …", "Basic …", "token …"
    local q = p
    while is_alnum(lower:byte(q)) do
      q = q + 1
    end
    if q > p and lower:byte(q) == 32 then
      p = q + 1
    end
    local c = lower:byte(p)
    -- something stands there, and it is not a variable to be filled in
    if c ~= nil and not is_space(c) and not is_quote(c) and c ~= 36 then
      return true
    end
  end
  local from = 1
  while true do
    i, j = lower:find('bearer ', from, true)
    if not i then
      break
    end
    if not is_alnum(lower:byte(i - 1)) then
      local n = 0
      while true do
        local b = line:byte(j + 1 + n)
        -- [A-Za-z0-9._~+/=-]
        if is_word(b) or b == 46 or b == 126 or b == 43 or b == 47 or b == 61 then
          n = n + 1
        else
          break
        end
      end
      if n >= 8 then
        return true
      end
    end
    from = j + 1
  end
  from = 1
  while true do
    i, j = lower:find('basic ', from, true)
    if not i then
      break
    end
    if not is_alnum(lower:byte(i - 1)) then
      local n, marked = 0, false
      while true do
        local b = line:byte(j + 1 + n)
        -- [A-Za-z0-9+/=]
        if is_alnum(b) or b == 43 or b == 47 or b == 61 then
          n = n + 1
          marked = marked or is_digit(b) or b == 61
        else
          break
        end
      end
      if n >= 12 and marked then
        return true
      end
    end
    from = j + 1
  end
  return false
end

-- 3. A URL with a name and a password in it: scheme://user:pass@host. And
-- one still being typed, where the `@` has not come yet: scheme://user:pa -
-- told from host:port by what follows the colon not being a number (an
-- image reference, docker://name:tag, is the one thing let through).
local function secret_url(line, lower)
  local from = 1
  while true do
    local i, j = line:find('://', from, true)
    if not i then
      return false
    end
    local e = j + 1
    while true do
      local b = line:byte(e)
      -- to the end of the authority: / ? # white space or a quote
      if b == nil or is_space(b) or b == 47 or b == 63 or b == 35 or is_quote(b) then
        break
      end
      e = e + 1
    end
    local authority = line:sub(j + 1, e - 1)
    local at
    for k = #authority, 1, -1 do
      if authority:byte(k) == 64 then
        at = k
        break
      end
    end
    local colon = authority:find(':', 1, true)
    if at then
      if colon and colon > 1 and colon + 1 <= at - 1 and authority:byte(colon + 1) ~= 36 then
        return true
      end
    elseif colon and colon > 1 and colon < #authority and authority:byte(1) ~= 91 then
      local s = i
      while s > 1 and is_name(lower:byte(s - 1)) do
        s = s - 1
      end
      local scheme = lower:sub(s, i - 1)
      local rest = authority:sub(colon + 1)
      if scheme ~= 'docker' and scheme ~= 'oci' and rest:byte(1) ~= 36 and rest:find('%D') then
        return true
      end
    end
    from = j + 1
  end
end

local STRONG_NAMES = { 'password', 'passwd', 'passphrase', 'secret', 'token', 'credential' }

local function has_part(name, part)
  for piece in name:gmatch('[^%-_%.]+') do
    if piece == part then
      return true
    end
  end
  return false
end

-- Is this name (lowered) one a secret is kept under? 'strong': it says so
-- outright. 'weak': it may (a key, an auth, a pwd), and then a value that
-- is plainly a path is let through. nil: no.
--   sep: 61 for name=value, 58 for name: value
local function secret_name(run, sep)
  local option = run:byte(1) == 45
  local name = run:gsub('^[%-%.]+', '')
  if name == '' or name == 'pwd' or name == 'oldpwd' then
    return nil
  end
  if option and name:sub(1, 3) == 'no-' then
    return nil
  end
  for _, word in ipairs(STRONG_NAMES) do
    if name:find(word, 1, true) then
      return 'strong'
    end
  end
  local weak
  if sep == 58 then
    weak = (name:find('key', 1, true) ~= nil and name:find('api', 1, true) ~= nil) or has_part(name, 'auth')
  elseif option then
    weak = has_part(name, 'key')
      or has_part(name, 'apikey')
      or has_part(name, 'auth')
      or has_part(name, 'pwd')
      or has_part(name, 'pass')
  else
    weak = name:find('key', 1, true) ~= nil or name:find('auth', 1, true) ~= nil or name:find('pwd', 1, true) ~= nil
  end
  return weak and 'weak' or nil
end

-- Does a value stand at position v of the line that could be the secret
-- itself? Not nothing, not a reference to a variable ($NAME, outside single
-- quotes), and for a 'weak' name not a path.
local function secret_value(line, v, kind)
  local quote = line:byte(v)
  if is_quote(quote) then
    v = v + 1
  else
    quote = nil
  end
  local c = line:byte(v)
  if c == nil or is_space(c) or is_quote(c) then
    return false
  end
  if c == 36 and quote ~= 39 then
    return false
  end
  if kind == 'weak' then
    local d = line:byte(v + 1)
    if c == 47 or c == 126 or (c == 46 and (d == 47 or d == 46)) then
      return false
    end
    -- a number is a column or a count, not a key
    local e = v
    while is_digit(line:byte(e)) or line:byte(e) == 44 or line:byte(e) == 46 do
      e = e + 1
    end
    local after = line:byte(e)
    if e > v and (after == nil or is_space(after) or is_quote(after)) then
      return false
    end
  end
  return true
end

-- 4. name=value and name: value, wherever they stand: an assignment, an
-- export, an option with `=`, a header, a field of JSON, a part of a query.
local function secret_assignment(line, lower)
  local n = #lower
  local i = 1
  while i <= n do
    if is_name(lower:byte(i)) then
      local j = i
      while is_name(lower:byte(j + 1)) do
        j = j + 1
      end
      local p = j + 1
      local quoted = is_quote(lower:byte(p))
      if quoted then
        p = p + 1
      end
      local sep = lower:byte(p)
      if sep == 61 or sep == 58 then
        local run = lower:sub(i, j)
        local kind = secret_name(run, sep)
        if kind then
          local v = p + 1
          local ok = true
          if sep == 58 then
            local spaced = lower:byte(v) == 32
            if spaced then
              v = v + 1
            end
            -- name:value with nothing between is a header only when it
            -- looks like one; host:port and image:tag are far more common
            ok = (spaced or quoted or run:sub(1, 2) == 'x-') and lower:byte(v) ~= 47
          end
          if ok and secret_value(line, v, kind) then
            return true
          end
        end
      end
      i = j + 1
    else
      i = i + 1
    end
  end
  return false
end

local function unquoted(token)
  local q = token:byte(1)
  if is_quote(q) then
    token = token:sub(2)
    if token:byte(#token) == q then
      token = token:sub(1, #token - 1)
    end
  end
  return token
end

-- user:pass, as curl's -u takes it
local function is_user_pass(value)
  local v = unquoted(value)
  local colon = v:find(':', 1, true)
  if not colon or colon == 1 or colon == #v or v:byte(colon + 1) == 36 then
    return false
  end
  return not (v:sub(1, colon - 1):match('^%d+$') and v:sub(colon + 1):match('^%d+$'))
end

local STRONG_PARTS = {
  password = true,
  passwd = true,
  passphrase = true,
  pass = true,
  token = true,
  secret = true,
  apikey = true,
  credential = true,
  credentials = true,
}

-- { the programs, the option, value attached (-pVALUE), value apart (-p VALUE) }
local SECRET_CLIENTS = {
  { { 'mysql', 'mariadb', 'mysqldump', 'mariadb-dump', 'mysqladmin', 'mariadb-admin', 'mysqlimport', 'mysqlcheck', 'mysqlsh', 'mycli' }, '-p', true, false },
  { { 'sshpass' }, '-p', true, true },
  { { '7z', '7za', '7zr', '7zz', 'rar', 'unrar' }, '-p', true, false },
  { { 'zip', 'unzip' }, '-P', true, true },
  { { 'redis-cli', 'valkey-cli', 'redis-benchmark' }, '-a', false, true },
  { { 'ldapsearch', 'ldapmodify', 'ldapadd', 'ldapdelete', 'ldapwhoami', 'ldappasswd' }, '-w', true, true },
  { { 'mongo', 'mongosh', 'mongodump', 'mongorestore', 'mongoexport', 'mongoimport' }, '-p', true, true },
  { { 'mosquitto_pub', 'mosquitto_sub' }, '-P', false, true },
  { { 'login' }, '-p', true, true },
}

local USER_PASS_CLIENTS = { 'curl', 'wget', 'http', 'https', 'xh', 'aria2c', 'ab', 'svn' }
local USER_PASS_OPTIONS = { ['-u'] = true, ['--user'] = true, ['--proxy-user'] = true, ['-U'] = true, ['-A'] = true, ['-a'] = true }

-- 5 and 6. Options whose value is a word of its own, a program's own way of
-- taking a password, and lines that feed one to a program.
local function secret_words(line, lower)
  local tokens, lowered, words = {}, {}, {}
  for token in line:gmatch('%S+') do
    tokens[#tokens + 1] = token
  end
  for token in lower:gmatch('%S+') do
    lowered[#lowered + 1] = token
    local base = unquoted(token):match('([^/]+)$')
    if base then
      words[base] = true
    end
  end
  for i, token in ipairs(lowered) do
    if token == '--password-stdin' then
      return true
    end
    if token:sub(1, 2) == '--' and not token:find('=', 1, true) and token:sub(3, 5) ~= 'no-' then
      local name = token:sub(3)
      local kind
      local parts = 0
      local key = false
      for piece in name:gmatch('[^%-_]+') do
        parts = parts + 1
        if STRONG_PARTS[piece] then
          kind = 'strong'
        elseif piece == 'auth' or piece == 'pwd' then
          kind = kind or 'weak'
        elseif piece == 'key' then
          key = true
        end
      end
      if key and parts >= 2 then
        kind = kind or 'weak'
      end
      local value = tokens[i + 1]
      if kind and value and value:byte(1) ~= 45 and secret_value(value, 1, kind) then
        return true
      end
    end
    if unquoted(tokens[i]):sub(1, 5) == 'pass:' and #unquoted(tokens[i]) > 5 then
      return true -- openssl's -passin pass:…
    end
  end
  for _, client in ipairs(SECRET_CLIENTS) do
    local there = false
    for _, name in ipairs(client[1]) do
      there = there or words[name] == true
    end
    if there then
      local flag = client[2]
      for i, token in ipairs(tokens) do
        if token == flag then
          local value = tokens[i + 1]
          if client[4] and value and value:byte(1) ~= 45 and secret_value(value, 1, 'strong') then
            return true
          end
        elseif client[3] and token:sub(1, #flag) == flag and token:sub(1, 2) ~= '--' then
          return true
        end
      end
    end
  end
  local asks = false
  for _, name in ipairs(USER_PASS_CLIENTS) do
    asks = asks or words[name] == true
  end
  if asks then
    for i, token in ipairs(tokens) do
      if USER_PASS_OPTIONS[token] then
        if tokens[i + 1] and is_user_pass(tokens[i + 1]) then
          return true
        end
      elseif token:sub(1, 7) == '--user=' then
        if is_user_pass(token:sub(8)) then
          return true
        end
      elseif token:sub(1, 13) == '--proxy-user=' then
        if is_user_pass(token:sub(14)) then
          return true
        end
      elseif token:sub(1, 2) == '-u' and #token > 2 and is_user_pass(token:sub(3)) then
        return true
      end
    end
  end
  if words['chpasswd'] then
    return true
  end
  local dash_s, stdin, flag_b = false, false, false
  for _, token in ipairs(tokens) do
    dash_s = dash_s or token == '-S'
    stdin = stdin or token == '--stdin'
    flag_b = flag_b or token:match('^%-%a*b%a*$') ~= nil
  end
  return (words['sudo'] == true and dash_s) or (words['passwd'] == true and stdin) or (words['htpasswd'] == true and flag_b)
end

-- 7. A long word that looks random: 32 or more of [A-Za-z0-9+/=_-] with a
-- small letter, a capital and two digits in it, and not a path (at most two
-- slashes). A commit's hash and a UUID are not: they have no capitals.
local function secret_random(line)
  local n = #line
  local i = 1
  while i <= n do
    local b = line:byte(i)
    if is_word(b) or b == 43 or b == 47 or b == 61 then
      local j = i
      local small, capital, digits, slashes = false, false, 0, 0
      while true do
        b = line:byte(j)
        if b == nil or not (is_word(b) or b == 43 or b == 47 or b == 61) then
          break
        end
        if b >= 97 and b <= 122 then
          small = true
        elseif b >= 65 and b <= 90 then
          capital = true
        elseif is_digit(b) then
          digits = digits + 1
        elseif b == 47 then
          slashes = slashes + 1
        end
        j = j + 1
      end
      if j - i >= 32 and small and capital and digits >= 2 and slashes <= 2 then
        return true
      end
      i = j
    else
      i = i + 1
    end
  end
  return false
end

-- What stands in a context file in place of a command that looked as if it
-- held a secret (its output goes with it), and of a line of output or of
-- the screen that did.
M.SECRET_COMMAND = '[a command that looked as if it held a secret was left out, with its output]'
M.SECRET_LINE = '[a line that looked as if it held a secret was left out]'

-- Text for a context file, a line at a time: a line that looks as if it
-- holds a secret is replaced by M.SECRET_LINE.
function M.scrub(text)
  if type(text) ~= 'string' or text == '' then
    return text
  end
  local out = {}
  local n = 0
  local ended = text:sub(-1) == '\n'
  for line in (ended and text or (text .. '\n')):gmatch('([^\n]*)\n') do
    n = n + 1
    out[n] = M.looks_secret(line) and M.SECRET_LINE or line
  end
  return table.concat(out, '\n') .. (ended and '\n' or '')
end

function M.looks_secret(line)
  if type(line) ~= 'string' or line == '' then
    return false
  end
  local lower = line:lower()
  return secret_beginning(line)
    or secret_header(line, lower)
    or secret_url(line, lower)
    or secret_assignment(line, lower)
    or secret_words(line, lower)
    or secret_random(line)
end

local function zone_before(a, b)
  if a.start_y ~= b.start_y then
    return a.start_y < b.start_y
  end
  return (a.start_x or 0) < (b.start_x or 0)
end

-- blocks_from_zones(zones, text_of, limits) -> the last command blocks.
--   zones:   the pane's semantic zones, each { start_y, start_x, end_y, end_x,
--            semantic_type = 'Prompt' | 'Input' | 'Output' }
--   text_of: function(zone) -> text; called only for the zones that are used
--   limits:  { blocks, output_lines, output_bytes }
--   known:   function(zone) -> seq|nil, exit|nil: what the pane's own shell
--            said of that command (its status records); optional
-- A block is a command line (an Input zone) that was run, with the output
-- that followed it. The line still being typed (the last Input zone, with
-- nothing after it) is not a block. The exit status is null where the
-- shell did not say it.
function M.blocks_from_zones(zones, text_of, limits, known)
  local blocks = M.array({})
  if type(zones) ~= 'table' or limits.blocks <= 0 then
    return blocks
  end
  local sorted = {}
  for _, z in ipairs(zones) do
    if type(z) == 'table' and type(z.start_y) == 'number' then
      sorted[#sorted + 1] = z
    end
  end
  table.sort(sorted, zone_before)

  -- group: an Input zone, the Output zones up to the next Input or Prompt
  local groups = {}
  local current
  for _, z in ipairs(sorted) do
    local kind = z.semantic_type
    if kind == 'Input' then
      current = { input = z, outputs = {}, closed = false }
      groups[#groups + 1] = current
    elseif kind == 'Output' then
      if current and not current.ended then
        current.outputs[#current.outputs + 1] = z
        current.closed = true
      end
    elseif kind == 'Prompt' then
      if current then
        current.closed = true
        current.ended = true
      end
    end
  end

  local first = 1
  local run = {}
  for _, g in ipairs(groups) do
    if g.closed then
      run[#run + 1] = g
    end
  end
  if #run > limits.blocks then
    first = #run - limits.blocks + 1
  end
  for i = first, #run do
    local g = run[i]
    local command = M.clean(text_of(g.input) or '', true)
    command = command:gsub('%s+$', '')
    local secret = M.looks_secret((command:gsub('\n', ' ')))
    for line in (command .. '\n'):gmatch('([^\n]*)\n') do
      secret = secret or M.looks_secret(line)
    end
    local seq, exit
    if type(known) == 'function' then
      seq, exit = known(g.input)
    end
    if type(exit) ~= 'number' then
      exit = M.null
    end
    if secret then
      -- neither the command nor what it printed: the zones' text of its
      -- output is not even fetched
      blocks[#blocks + 1] = { seq = seq, command = M.SECRET_COMMAND, exit = exit, output = '' }
    else
      command = M.tail(command, 50, 4096)
      local out = {}
      for _, z in ipairs(g.outputs) do
        out[#out + 1] = text_of(z) or ''
      end
      local output = M.clean(table.concat(out, '\n'), true)
      output = output:gsub('%s+$', '')
      output = M.scrub(M.tail(output, limits.output_lines, limits.output_bytes))
      blocks[#blocks + 1] = { seq = seq, command = command, exit = exit, output = output }
    end
  end
  return blocks
end

M.CONTEXT_KEYS = { 'version', 'pane', 'cwd', 'shell', 'host', 'blocks', 'screen', 'seq', 'command', 'exit', 'output' }

-- context(args) -> the table that becomes the context file, or nil and
-- 'empty' when it would hold nothing: no block and no screen. The engine
-- refuses such a file (and a display started with one does not start), so
-- then the question goes alone.
--   args: { pane = <int>, cwd = <string>|nil, shell = <string>|nil,
--           blocks = <list>, screen = <string>|nil,
--           version = 1|2 (default 1), host = <string>|nil (version 2) }
-- `screen` is only kept when there is no block (a shell with no integration).
-- Version 1 carries no `host` and no `seq`: an engine that reads only 1
-- refuses a file of any other version.
function M.context(args)
  local blocks = args.blocks or M.array({})
  local v2 = args.version == M.CONTEXT_VERSION_2
  local ctx = {
    version = v2 and M.CONTEXT_VERSION_2 or M.CONTEXT_VERSION,
    pane = args.pane,
    cwd = args.cwd or '',
    blocks = blocks,
  }
  if args.shell then
    ctx.shell = args.shell
  end
  if v2 and type(args.host) == 'string' and args.host ~= '' then
    ctx.host = M.one_line(args.host, 255)
  end
  for _, b in ipairs(blocks) do
    if not v2 or type(b.seq) ~= 'number' or b.seq < 0 or b.seq ~= math.floor(b.seq) then
      b.seq = nil
    end
  end
  if #blocks == 0 and type(args.screen) == 'string' and args.screen ~= '' then
    ctx.screen = args.screen
  end
  if #blocks == 0 and ctx.screen == nil then
    return nil, 'empty'
  end
  return ctx
end

-- encode_context(ctx, max_bytes) -> JSON text under max_bytes: the oldest
-- blocks go first, then the screen is cut from its start.
function M.encode_context(ctx, max_bytes)
  max_bytes = max_bytes or M.LIMITS.total_bytes
  local json = M.json_encode(ctx, M.CONTEXT_KEYS)
  while #json >= max_bytes and #ctx.blocks > 0 do
    table.remove(ctx.blocks, 1)
    json = M.json_encode(ctx, M.CONTEXT_KEYS)
  end
  while #json >= max_bytes and ctx.screen and #ctx.screen > 0 do
    -- how much the file holds without the screen, and how many bytes of
    -- file one byte of screen costs (a line break is two in JSON)
    local screen = ctx.screen
    ctx.screen = nil
    local base = #M.json_encode(ctx, M.CONTEXT_KEYS)
    local room = max_bytes - base - 16
    local keep = 0
    if room > 0 then
      local cost = (#json - base) / #screen
      keep = math.min(math.floor(room / cost) - 1, #screen - 1)
    end
    if keep > 0 then
      ctx.screen = M.tail(screen, nil, keep)
    end
    json = M.json_encode(ctx, M.CONTEXT_KEYS)
  end
  return json
end

-- Context files are named so that their age can be read from the name:
-- context-<unix seconds>-<random hex>.json
function M.context_file_name(now, random_hex)
  return string.format('context-%d-%s.json', math.floor(now), random_hex)
end

-- The age in seconds of a context file by its name; nil when the name is not
-- one of ours (and so must never be removed).
function M.context_file_age(name, now)
  local base = name:match('([^/\\]+)$') or name
  local stamp = base:match('^context%-(%d+)%-%x+%.json$')
  if not stamp then
    return nil
  end
  return now - tonumber(stamp)
end

function M.is_stale_context_file(name, now)
  local age = M.context_file_age(name, now)
  return age ~= nil and age > M.LIMITS.stale_seconds
end

function M.hex(bytes)
  return (bytes:gsub('.', function(c)
    return string.format('%02x', c:byte())
  end))
end

----------------------------------------------------------------------------
-- What is sent into a LLeMbas pane

-- The question as it is pasted: no control character but a line break can be
-- in it, so nothing in it can end the paste or act as a key.
function M.question_text(line)
  local s = M.clean(line, true)
  s = s:gsub('^%s+', ''):gsub('%s+$', '')
  if #s > M.LIMITS.question_bytes then
    s = M.tail(s, nil, M.LIMITS.question_bytes)
  end
  return s
end

-- The line that hands a context file to a running session.
function M.context_command(path)
  return '/terminal-context ' .. M.clean(path, false)
end

-- What is written into a LLeMbas pane to ask a question: the context line
-- (when there is a file) and Enter, then the question as a bracketed paste
-- and Enter. One string, so that it is one write and nothing can overtake
-- anything: the terminal's own paste call is delivered later than a plain
-- write, and Enter would arrive before the text. The question is
-- M.question_text's result: no ESC is left in it to end the paste early.
function M.ask_bytes(question, context_path)
  local out = ''
  if context_path then
    out = M.context_command(context_path) .. '\r'
  end
  return out .. '\27[200~' .. M.question_text(question) .. '\27[201~\r'
end

----------------------------------------------------------------------------
-- The LLeMbas CLI

-- '2.0.0-beta.17' -> { 2, 0, 0, pre = { 'beta', 17 } }; nil when it is not a
-- version. Reads the first thing that looks like one in the text.
function M.parse_version(text)
  if type(text) ~= 'string' then
    return nil
  end
  local a, b, c, rest = text:match('(%d+)%.(%d+)%.(%d+)([%w%.%-]*)')
  if not a then
    return nil
  end
  local v = { tonumber(a), tonumber(b), tonumber(c) }
  local pre = rest:match('^%-([%w%.%-]+)')
  if pre then
    v.pre = {}
    for part in pre:gmatch('[^%.]+') do
      v.pre[#v.pre + 1] = tonumber(part) or part
    end
  end
  return v
end

-- compare_versions(a, b) -> -1, 0 or 1 by the rules of semantic versioning
-- (a pre-release sorts before its release); nil when either is not a version.
function M.compare_versions(a, b)
  local va = type(a) == 'table' and a or M.parse_version(a)
  local vb = type(b) == 'table' and b or M.parse_version(b)
  if not va or not vb then
    return nil
  end
  for i = 1, 3 do
    if va[i] ~= vb[i] then
      return va[i] < vb[i] and -1 or 1
    end
  end
  if not va.pre and not vb.pre then
    return 0
  elseif not va.pre then
    return 1
  elseif not vb.pre then
    return -1
  end
  local n = math.max(#va.pre, #vb.pre)
  for i = 1, n do
    local x, y = va.pre[i], vb.pre[i]
    if x == nil then
      return -1
    elseif y == nil then
      return 1
    elseif x ~= y then
      local nx, ny = type(x) == 'number', type(y) == 'number'
      if nx and ny then
        return x < y and -1 or 1
      elseif nx then
        return -1
      elseif ny then
        return 1
      end
      return tostring(x) < tostring(y) and -1 or 1
    end
  end
  return 0
end

-- The names an older engine knows this terminal by are gone, so with one of
-- those nothing of LLeMbas works here: is this CLI (M.cli_info's table) of a
-- contract before M.CONTRACT?
function M.cli_before_contract(info)
  return type(info) == 'table' and type(info.contract) == 'number' and info.contract < M.CONTRACT
end

-- THE capability check of the display and what came with it, in one place.
-- What `lembas --version --json` printed, decoded: { version, terminal_contract,
-- capabilities = { names } }. Returns { version, contract, has = { name = true } },
-- or nil when it is not that (a CLI from before it answers with plain text).
function M.cli_info(decoded)
  if type(decoded) ~= 'table' or type(decoded.capabilities) ~= 'table' then
    return nil
  end
  local info = { has = {}, contract = 0, version = '' }
  if type(decoded.version) == 'string' then
    info.version = M.one_line(decoded.version, 64)
  end
  if type(decoded.terminal_contract) == 'number' then
    info.contract = decoded.terminal_contract
  end
  for _, name in ipairs(decoded.capabilities) do
    if type(name) == 'string' then
      info.has[name] = true
    end
  end
  return info
end

-- Does that CLI have this part (a key of M.CAP)?
function M.cli_has(info, part)
  local contract = M.CAP_CONTRACT[part] or M.CONTRACT
  return type(info) == 'table' and info.contract >= contract and info.has[M.CAP[part]] == true
end

function M.version_json_args(cli)
  return { cli, '--version', '--json' }
end

-- A model as it goes onto a command line or into a line for the display: one
-- word of plain characters. Only what looks like one is passed on.
function M.is_model_ref(ref)
  return type(ref) == 'string'
    and #ref > 0
    and #ref <= M.LIMITS.model_ref_chars
    and ref:match('^[%w][%w%._:/@%+%-]*$') ~= nil
end

-- The id of a conversation: the same id is the same conversation for the CLI,
-- so it is this run of the terminal (seed: when it first needed one) and the
-- tab. Characters: letters, digits, '.', '_', '-'.
function M.window_id(seed, tab_id)
  return string.format('t%d-%d', math.floor(seed), math.floor(tab_id))
end

-- THE command that starts the display, in one place.
--   o: { window = <id>, pane = <the person's pane>, context = <file>|nil,
--        mode = 'manual'|'auto'|nil, model = <ref>|nil, new = true|nil }
function M.display_args(cli, o)
  local args = { cli, 'terminal', '--window', o.window }
  if type(o.pane) == 'number' then
    args[#args + 1] = '--pane'
    args[#args + 1] = string.format('%d', o.pane)
  end
  if o.context then
    args[#args + 1] = '--terminal-context'
    args[#args + 1] = o.context
  end
  if M.is_model_ref(o.model) then
    args[#args + 1] = '-m'
    args[#args + 1] = o.model
  end
  if M.MODES[o.mode] then
    args[#args + 1] = '--mode'
    args[#args + 1] = o.mode
  end
  if o.new then
    args[#args + 1] = '--new'
  end
  return args
end

-- THE lines and keys the terminal sends to the display on the person's
-- behalf, in one place. Each is what is written to the display's pane.
--   M.display_line('model', ref) | ('mode', name) | ('new')
-- nil when the argument is not what that line takes.
function M.display_line(name, arg)
  if name == 'model' then
    if not M.is_model_ref(arg) then
      return nil
    end
    return '/model ' .. arg .. '\r'
  elseif name == 'mode' then
    if not M.MODES[arg] then
      return nil
    end
    return '/mode ' .. arg .. '\r'
  elseif name == 'new' then
    return '/new\r'
  end
  return nil
end

-- What answers an approval and what stops a turn, each a line of its own:
-- unambiguous, where a single key counts only while something is asked.
M.DISPLAY_KEYS = { approve = '/approve\r', always = '/always\r', deny = '/deny\r', stop = '/stop\r' }

-- The line that answers what the display asks: `which` is approve, always
-- or deny; `id` the number the engine gave what it asks (M.parse_ask), sent
-- with the answer when there is one, so that the display can refuse an
-- answer meant for something it asked before.
function M.answer_line(which, id)
  local line = M.DISPLAY_KEYS[which]
  if not line or which == 'stop' then
    return nil
  end
  if type(id) == 'string' and id:match('^%d+$') then
    return line:gsub('\r$', '') .. ' ' .. id .. '\r'
  end
  return line
end

-- The answer to a question card (kind `question`), typed on the ask line: a
-- number of the card's options, or `n` to skip it, as `/answer <n>`; nil for
-- anything else, which is then pasted as the answer in words.
function M.question_answer(text)
  local s = type(text) == 'string' and text:gsub('^%s+', ''):gsub('%s+$', '') or ''
  if s:match('^[1-9]$') or s == 'n' then
    return '/answer ' .. s .. '\r'
  end
  return nil
end

-- The display ends at once when it cannot start (not logged in, one runs for
-- this window already), and a pane that closes at once says nothing. So on
-- systems with a shell it is started through this, which keeps the pane with
-- the display's own sentence. The command's words are handed over as
-- arguments, never as text of the script.
--
-- Nothing here reads from the pane: a shell that waited for Enter would take
-- the person's next question for it. When the engine has ended, the
-- variables it published are emptied (an engine that was killed leaves them
-- standing), and the shell sleeps until Ctrl+C or until the layer closes the
-- pane, which it does when the next display starts.
M.DISPLAY_HOLD = '"$@"; s=$?; '
  .. [[printf '\033]1337;SetUserVar=%s=\007' lembas_state lembas_ask lembas_surface lembas_session lembas_model lembas_mode; ]]
  .. '[ "$s" -eq 0 ] && exit 0; '
  .. [[printf '\n[LLeMbas ended (status %s). Ctrl+C closes this pane; so does your next question.]\n' "$s"; ]]
  .. "trap 'exit 0' INT TERM HUP; while :; do sleep 3600; done"

function M.held(args)
  local out = { '/bin/sh', '-c', M.DISPLAY_HOLD, 'llembas-display' }
  for _, a in ipairs(args) do
    out[#out + 1] = a
  end
  return out
end

-- THE commands of the terminal's two models, in one place.
function M.models_args(cli)
  return { cli, 'terminal', 'models', '--json' }
end

-- which: 'main' or 'autocomplete'; ref: a model, or nil for "none of my own".
function M.models_set_args(cli, which, ref)
  local flag = which == 'autocomplete' and '--autocomplete' or '--main'
  return { cli, 'terminal', 'models', 'set', flag, M.is_model_ref(ref) and ref or 'default' }
end

-- What `lembas terminal models --json` printed, decoded, as what the layer
-- keeps: { main = <the chat model a display would start on>|nil,
--          autocomplete = <the autocomplete model>|nil,
--          choices = { main = { { id =, label = } … }, autocomplete = { … } } }
-- nil when it is not that.
function M.terminal_models(decoded)
  if type(decoded) ~= 'table' or type(decoded.models) ~= 'table' then
    return nil
  end
  local function ref_of(v)
    return M.is_model_ref(v) and v or nil
  end
  local main = type(decoded.main) == 'table' and decoded.main or {}
  local ac = type(decoded.autocomplete) == 'table' and decoded.autocomplete or {}
  local out = {
    main = ref_of(main.model) or ref_of(main.start),
    autocomplete = ref_of(ac.model) or ref_of(ac.account),
    choices = { main = {}, autocomplete = {} },
  }
  for _, m in ipairs(decoded.models) do
    if type(m) == 'table' then
      local name = type(m.name) == 'string' and M.one_line(m.name, 48) or ''
      local uses = type(m['for']) == 'table' and m['for'] or { 'main' }
      for _, use in ipairs(uses) do
        -- a display takes a model by its ref, a completion by its id
        local id = ref_of(use == 'autocomplete' and m.id or m.ref) or ref_of(m.id)
        local list = out.choices[use]
        if id and list then
          list[#list + 1] = { id = id, label = (name ~= '' and name ~= id) and (name .. '  ·  ' .. id) or id }
        end
      end
    end
  end
  return out
end

----------------------------------------------------------------------------
-- What the person chose, remembered: the engine's store of the terminal's
-- settings (`lembas terminal settings`), for this machine and for a working
-- directory. Everything the terminal assumes of it is in this part.

-- The settings, in the order they are shown. kind: 'switch' (on or off),
-- 'mode', 'model', 'width' (the display's part of the pane).
M.SETTINGS = {
  { key = 'ai', kind = 'switch', name = 'AI' },
  { key = 'autocomplete', kind = 'switch', name = 'AI autocomplete' },
  { key = 'suggestions', kind = 'switch', name = 'suggestions' },
  { key = 'highlight', kind = 'switch', name = 'syntax highlighting' },
  { key = 'mode', kind = 'mode', name = 'mode' },
  { key = 'main_model', kind = 'model', name = 'chat model' },
  { key = 'autocomplete_model', kind = 'model', name = 'autocomplete model' },
  { key = 'display_width', kind = 'width', name = 'display width' },
}

M.SETTING = {}
for _, s in ipairs(M.SETTINGS) do
  M.SETTING[s.key] = s
end

-- what the store takes for the display's width
M.WIDTH_MIN, M.WIDTH_MAX = 0.2, 0.6

-- A value of a setting as the layer keeps it, from what the store said or
-- what the person picked; nil when it is not a value of that setting.
function M.setting_value(key, v)
  local s = M.SETTING[key]
  if not s then
    return nil
  end
  if s.kind == 'switch' then
    if v == true or v == 'true' or v == 'on' then
      return true
    elseif v == false or v == 'false' or v == 'off' then
      return false
    end
    return nil
  elseif s.kind == 'mode' then
    return M.MODES[v] and v or nil
  elseif s.kind == 'model' then
    return M.is_model_ref(v) and v or nil
  elseif s.kind == 'width' then
    local n = tonumber(v)
    if not n or n ~= n or n <= 0 then
      return nil
    end
    -- a part of the pane, or the same in percent
    if n > 1 then
      n = n / 100
    end
    if n < M.WIDTH_MIN or n > M.WIDTH_MAX then
      return nil
    end
    return n
  end
  return nil
end

-- A value as it is written on the engine's command line; nil when it is none.
function M.setting_text(key, v)
  v = M.setting_value(key, v)
  if v == nil then
    return nil
  end
  if type(v) == 'boolean' then
    return v and 'true' or 'false'
  elseif type(v) == 'number' then
    return string.format('%.2f', v)
  end
  return v
end

-- A value as the person reads it.
function M.setting_shown(key, v)
  local s = M.SETTING[key]
  if v == nil or not s then
    return s and s.kind == 'model' and "the LLeMbas CLI's own choice" or 'not set'
  end
  if type(v) == 'boolean' then
    return v and 'on' or 'off'
  elseif type(v) == 'number' then
    return string.format('%d%%', math.floor(v * 100 + 0.5))
  end
  return M.one_line(tostring(v), 64)
end

-- THE commands of the store, in one place.
function M.settings_args(cli, cwd)
  return { cli, 'terminal', 'settings', '--cwd', cwd, '--json' }
end

-- level: 'here' (the directory `cwd`) or 'everywhere' (this machine).
-- value nil: the key is removed at that level. nil when there is nothing to run.
function M.settings_set_args(cli, level, cwd, key, value)
  if not M.SETTING[key] then
    return nil
  end
  local text = 'default'
  if value ~= nil then
    text = M.setting_text(key, value)
    if not text then
      return nil
    end
  end
  local args = { cli, 'terminal', 'settings', 'set' }
  if level == 'here' then
    if type(cwd) ~= 'string' or cwd:sub(1, 1) ~= '/' then
      return nil
    end
    args[#args + 1] = '--cwd'
    args[#args + 1] = cwd
  else
    args[#args + 1] = '--global'
  end
  args[#args + 1] = '--json'
  args[#args + 1] = key .. '=' .. text
  return args
end

function M.settings_forget_args(cli, cwd)
  return { cli, 'terminal', 'settings', 'forget', '--cwd', cwd, '--json' }
end

-- What `lembas terminal settings --cwd <dir> --json` printed, decoded, as the
-- flat table the layer keeps for a directory:
--   directory = <the path of the directory's own entry>, or '' when it has none
--   v_<key>   = the value that applies (absent: none)
--   f_<key>   = where it comes from: 'default', 'global' or 'directory'
--   p_<key>   = for 'directory', the path of the entry it comes from
-- nil when it is not that. Only values of the right kind are kept; a value
-- that is not one counts as "default", so a store this layer does not
-- understand changes nothing.
function M.settings_entry(decoded)
  if type(decoded) ~= 'table' or type(decoded.effective) ~= 'table' then
    return nil
  end
  local from = type(decoded.from) == 'table' and decoded.from or {}
  local e = { directory = '' }
  if type(decoded.directory) == 'table' and type(decoded.directory.path) == 'string' then
    e.directory = M.one_line(decoded.directory.path, 1024)
  end
  for _, s in ipairs(M.SETTINGS) do
    local v = M.setting_value(s.key, decoded.effective[s.key])
    local f = from[s.key]
    if v == nil or type(f) ~= 'string' or f == '' or f == 'default' then
      e['f_' .. s.key] = 'default'
      if v ~= nil then
        e['v_' .. s.key] = v
      end
    elseif f == 'global' then
      e['f_' .. s.key] = 'global'
      e['v_' .. s.key] = v
    else
      e['f_' .. s.key] = 'directory'
      e['p_' .. s.key] = M.one_line(f, 1024)
      e['v_' .. s.key] = v
    end
  end
  return e
end

-- Where a value comes from, as the person reads it.
--   from: 'directory' | 'global' | 'default' | 'session' | 'config'
function M.setting_source(from, path)
  if from == 'directory' then
    return 'here (' .. M.one_line(path or '', 60) .. ')'
  elseif from == 'global' then
    return 'everywhere'
  elseif from == 'session' then
    return 'until the terminal closes'
  elseif from == 'config' then
    return 'the configuration'
  end
  return 'default'
end

-- One line of the settings list: "mode: auto  ·  here (/home/me/project)".
function M.setting_line(key, value, from, path)
  local s = M.SETTING[key]
  return string.format('%s: %s  ·  %s', s and s.name or key, M.setting_shown(key, value), M.setting_source(from, path))
end

-- Is `host`, as a pane's shell named the machine of its directory, the
-- machine called `mine`? An empty host and localhost are; otherwise by name,
-- whole or by the first label, without case. Unknown `mine`: taken as yes.
function M.same_host(host, mine)
  if type(host) ~= 'string' or host == '' or host:lower() == 'localhost' then
    return true
  end
  if type(mine) ~= 'string' or mine == '' then
    return true
  end
  local a, b = host:lower(), mine:lower()
  return a == b or a:match('^[^%.]*') == b:match('^[^%.]*')
end

-- What stands before the question on the ask line, so that the person sees
-- which model and mode will answer before sending: "llembas qwen · auto".
function M.ask_prefix(model, mode, screen)
  local parts = {}
  if type(model) == 'string' and model ~= '' then
    parts[#parts + 1] = M.one_line(model, 40)
  end
  if type(mode) == 'string' and mode ~= '' then
    parts[#parts + 1] = M.one_line(mode, 16)
  end
  if screen then
    parts[#parts + 1] = 'this screen'
  end
  if #parts == 0 then
    return 'llembas'
  end
  return 'llembas ' .. table.concat(parts, ' · ')
end

----------------------------------------------------------------------------
-- Keys that LLeMbas IDE has too

-- The user variable by which LLeMbas IDE says that it is the program in front
-- of a pane: '1' while it runs, emptied when it leaves. Whatever runs in a
-- pane can set it; all it does is send that pane the keys below.
M.IDE_VAR = 'llembas_ide'

-- The chords of the family, as { key, mods }.
M.IDE_KEYS = {
  { 'A', 'CTRL|SHIFT' },
  { 'Tab', 'CTRL' },
  { 'M', 'CTRL|SHIFT' },
  { 'M', 'CTRL|ALT' },
  { 'A', 'CTRL|ALT' },
  { 'I', 'CTRL|SHIFT' },
  { 'G', 'CTRL|SHIFT' },
  { 'Y', 'CTRL|SHIFT' },
  { 'J', 'CTRL|SHIFT' },
  { 'Y', 'CTRL|ALT|SHIFT' },
  { 'E', 'CTRL|SHIFT' },
  { 'D', 'CTRL|SHIFT' },
  { 'P', 'CTRL|SHIFT' },
  { 'LeftArrow', 'ALT' },
  { 'RightArrow', 'ALT' },
}

-- What the terminal does with a chord of the family that no key of the layer
-- has, where it does anything: { action name, argument }. A chord that is not
-- here and that no key of the layer has is not bound at all, and reaches the
-- program in the pane as every unbound key does.
M.IDE_TERMINAL_KEYS = {
  ['CTRL|SHIFT+P'] = { 'ActivateCommandPalette' },
  ['CTRL+TAB'] = { 'ActivateTabRelative', 1 },
}

local MOD_BITS = { SHIFT = 1, ALT = 2, CTRL = 4, SUPER = 8 }
local MOD_ORDER = { 'CTRL', 'ALT', 'SHIFT', 'SUPER' }

-- The modifiers of a binding ('CTRL|SHIFT', 'SHIFT | CTRL', 'NONE') as the
-- protocol's bits (shift 1, alt 2, ctrl 4, super 8); nil for a word that is
-- none of them.
function M.mod_bits(mods)
  if type(mods) ~= 'string' then
    return nil
  end
  local bits, seen = 0, {}
  for word in mods:gmatch('[^|%s]+') do
    local name = word:upper()
    if name == 'OPT' or name == 'META' then
      name = 'ALT'
    elseif name == 'CMD' or name == 'WIN' then
      name = 'SUPER'
    end
    if name ~= 'NONE' then
      local bit = MOD_BITS[name]
      if not bit then
        return nil
      end
      if not seen[name] then
        seen[name] = true
        bits = bits + bit
      end
    end
  end
  return bits
end

-- A chord in one spelling, to compare two: 'CTRL|SHIFT+A'. nil for what is none.
function M.chord(key, mods)
  local bits = M.mod_bits(mods)
  if type(key) ~= 'string' or key == '' or not bits then
    return nil
  end
  local names = {}
  for _, name in ipairs(MOD_ORDER) do
    local bit = MOD_BITS[name]
    if bits % (bit * 2) >= bit then
      names[#names + 1] = name
    end
  end
  return table.concat(names, '|') .. '+' .. key:upper()
end

-- The event behind such a chord: 'llembas-pass-ctrl-shift-p'.
function M.pass_event(chord)
  return 'llembas-pass-' .. (chord:lower():gsub('[|+]', '-'))
end

local IDE_CHORDS
-- Is this chord one of the family's?
function M.is_ide_chord(key, mods)
  if not IDE_CHORDS then
    IDE_CHORDS = {}
    for _, k in ipairs(M.IDE_KEYS) do
      IDE_CHORDS[M.chord(k[1], k[2])] = true
    end
  end
  local c = M.chord(key, mods)
  return c ~= nil and IDE_CHORDS[c] == true
end

-- The bytes a chord is for a program that reads the kitty keyboard protocol
-- (its first level, "disambiguate escape codes", which is also the older
-- CSI u form): CSI <key> ; <1 + modifiers> u, where <key> is the code point
-- of the key without Shift (a = 97, Tab = 9); the arrows keep their own form,
-- CSI 1 ; <1 + modifiers> D and C. Written by hand because the terminal's
-- "send this key" goes through its older encoder, in which Ctrl+Shift+A and
-- Ctrl+A are the same byte. nil for a key this does not know, and for a chord
-- with no modifier.
function M.ide_key_bytes(key, mods)
  local bits = M.mod_bits(mods)
  if type(key) ~= 'string' or not bits or bits == 0 then
    return nil
  end
  local m = bits + 1
  local name = key:upper()
  if name == 'LEFTARROW' then
    return string.format('\27[1;%dD', m)
  elseif name == 'RIGHTARROW' then
    return string.format('\27[1;%dC', m)
  elseif name == 'TAB' then
    return string.format('\27[9;%du', m)
  elseif #key == 1 and key:match('^[%a%d]$') then
    return string.format('\27[%d;%du', key:lower():byte(), m)
  end
  return nil
end

-- Is LLeMbas IDE the program in front of a pane, by what the pane's user
-- variables say?
function M.ide_in_front(vars)
  return type(vars) == 'table' and vars[M.IDE_VAR] == '1'
end

-- Is this path a configuration file of the terminal's earlier name
-- (LLeMbas TTY, up to 1.0.0-beta.5), which is still read where it is?
function M.is_old_config(path)
  if type(path) ~= 'string' then
    return false
  end
  local name = path:match('([^/\\]+)$') or ''
  return name == 'llembas-tty.lua' or name == '.llembas-tty.lua'
end

-- Where that file belongs now: beside where it is, under the new name.
function M.new_config_path(path)
  local dir, name = path:match('^(.*)[/\\]([^/\\]+)$')
  if not dir then
    return 'llembas-term.lua'
  end
  if name == '.llembas-tty.lua' then
    return dir .. '/.llembas-term.lua'
  end
  local parent = dir:match('^(.*)[/\\]llembas%-tty$')
  if parent then
    return parent .. '/llembas-term/llembas-term.lua'
  end
  return dir .. '/llembas-term.lua'
end

----------------------------------------------------------------------------
-- A pane's status record: what the shell integration says at every prompt
-- (llembas/shell/llembas-term.sh), as the user variable `llembas_term_status`.

M.STATUS_VAR = 'llembas_term_status'

-- parse_status(text) -> { id, seq, state, exit|nil, ran, time|nil, shell|nil,
-- cwd|nil, host|nil } or nil when the text is not a record. It is what a pane
-- said of itself: text, never trusted for more than that.
function M.parse_status(text)
  if type(text) ~= 'string' or #text > M.LIMITS.status_bytes then
    return nil
  end
  local fields = {}
  local first = true
  for line in (text .. '\n'):gmatch('([^\n]*)\n') do
    line = line:gsub('\r$', '')
    if first then
      if line ~= 'llembas-term-status=1' then
        return nil
      end
      first = false
    elseif line ~= '' then
      local k, v = line:match('^([%w_%-]+)=(.*)$')
      if not k or #v > M.LIMITS.status_value_chars then
        return nil
      end
      if fields[k] == nil then
        fields[k] = M.clean(v, false)
      end
    end
  end
  if first then
    return nil
  end
  local id = fields.id
  if type(id) ~= 'string' or #id < 1 or #id > 64 or not id:match('^[%w%._:%-]+$') then
    return nil
  end
  local seq = fields.seq and fields.seq:match('^%d+$') and tonumber(fields.seq)
  if not seq then
    return nil
  end
  local state = fields.state or 'prompt'
  if state ~= 'prompt' and state ~= 'running' then
    return nil
  end
  local rec = { id = id, seq = seq, state = state, ran = fields.ran == '1' }
  if fields.exit and fields.exit:match('^%d+$') then
    local e = tonumber(fields.exit)
    if e <= 255 then
      rec.exit = e
    end
  end
  if fields.time and fields.time:match('^%d+$') then
    rec.time = tonumber(fields.time)
  end
  for _, k in ipairs { 'shell', 'cwd', 'host' } do
    if fields[k] and fields[k] ~= '' then
      rec[k] = fields[k]
    end
  end
  -- written by the shell itself on this machine (its process id), or by
  -- the terminal for what the pane said (via=uservar)
  if fields.pid and fields.pid:match('^%d+$') and #fields.pid <= 10 then
    rec.pid = tonumber(fields.pid)
  end
  if fields.via and fields.via ~= '' then
    rec.via = fields.via
  end
  return rec
end

-- THE rule for a pane's status record, in one place (S1 of the review: a
-- user variable is what the pane said, and any program can say it).
-- `file` is the record in the pane's status file, `alive` whether its
-- process still runs. A record the local shell wrote itself (a process id,
-- not `via`) of a shell that still runs is the authority: a user variable
-- never replaces it, and only it decides anything that matters - what goes
-- into the command history, the input mark by which LLeMbas places a
-- command. Returns 'shell' for such a record, else 'pane'.
function M.status_authority(file, alive)
  if type(file) == 'table' and type(file.pid) == 'number' and file.via == nil and alive == true then
    return 'shell'
  end
  return 'pane'
end

-- The record as the terminal writes it to the pane's status file when it
-- came by user variable: no process id (the shell may be on another machine)
-- and `via=uservar`, so that a reader knows it is what the pane said.
function M.status_text(rec)
  local lines = { 'llembas-term-status=1', 'id=' .. rec.id, string.format('seq=%d', rec.seq), 'state=' .. rec.state }
  if rec.exit then
    lines[#lines + 1] = string.format('exit=%d', rec.exit)
  end
  if rec.ran then
    lines[#lines + 1] = 'ran=1'
  end
  if rec.time then
    lines[#lines + 1] = string.format('time=%d', rec.time)
  end
  for _, k in ipairs { 'shell', 'host' } do
    if rec[k] then
      lines[#lines + 1] = k .. '=' .. rec[k]
    end
  end
  lines[#lines + 1] = 'via=uservar'
  if rec.cwd then
    lines[#lines + 1] = 'cwd=' .. rec.cwd
  end
  return table.concat(lines, '\n') .. '\n'
end

-- Is `a` the same moment of the same shell as `b`? Then the file is right as it is.
function M.same_status(a, b)
  return type(a) == 'table' and type(b) == 'table' and a.id == b.id and a.seq == b.seq and a.state == b.state
end

-- Where the status records are: the same rule the shell integration follows.
--   getenv: function(name) -> value|nil
function M.status_dir(getenv, home)
  local function abs(name)
    local v = getenv(name)
    if type(v) == 'string' and v:sub(1, 1) == '/' then
      return v
    end
    return nil
  end
  local explicit = abs 'LLEMBAS_TERM_STATUS_DIR'
  if explicit then
    return explicit
  end
  local runtime = abs 'XDG_RUNTIME_DIR'
  if runtime then
    return runtime .. '/llembas-term'
  end
  local state = abs 'XDG_STATE_HOME'
  if state then
    return state .. '/llembas-term'
  end
  if type(home) == 'string' and home ~= '' then
    return home .. '/.local/state/llembas-term'
  end
  return nil
end

-- The status directory of one run of the terminal: two terminals number
-- their panes alike, so each keeps its records apart.
function M.status_dir_of(base, pid)
  if type(base) ~= 'string' or type(pid) ~= 'number' then
    return base
  end
  return string.format('%s/status-%d', base, pid)
end

-- The process id in the name of such a directory; nil for any other name.
function M.status_dir_pid(path)
  local base = path:match('([^/\\]+)$') or path
  local pid = base:match('^status%-(%d+)$')
  return pid and tonumber(pid) or nil
end

function M.status_file_name(pane_id)
  return string.format('pane-%d.status', pane_id)
end

-- Where a program of the LLeMbas family may be, in the order tried. Each is an installation of
-- its own, the same one a person uses outside this terminal: the terminal carries no copy.
--   name:     'lembas' or 'llembas-ide'
--   explicit: the option naming its path (then only that)
--   home:     the person's home directory: <home>/.local/bin is where both installers put
--             their program, and a terminal started from a desktop's menu often has no PATH
--             entry for it
--   path:     $PATH
--   windows:  true on Windows
function M.program_candidates(name, explicit, home, path, windows)
  local list = {}
  if explicit then
    list[1] = explicit
    return list
  end
  local file = windows and (name .. '.exe') or name
  local sep = windows and '\\' or '/'
  local seen = {}
  local function add(dir)
    local candidate = dir .. sep .. file
    if not seen[candidate] then
      seen[candidate] = true
      list[#list + 1] = candidate
    end
  end
  if type(path) == 'string' then
    local pattern = windows and '[^;]+' or '[^:]+'
    for dir in path:gmatch(pattern) do
      add(dir)
    end
  end
  if not windows and type(home) == 'string' and home ~= '' then
    add(home .. '/.local/bin')
  end
  return list
end

function M.cli_candidates(explicit, home, path, windows)
  return M.program_candidates('lembas', explicit, home, path, windows)
end

function M.ide_candidates(explicit, home, path, windows)
  return M.program_candidates('llembas-ide', explicit, home, path, windows)
end

----------------------------------------------------------------------------
-- Words

-- The program that installs what is missing (llembas/setup/llembas-term-setup, beside the
-- terminal's own binaries).
M.SETUP_NAME = 'llembas-term-setup'

M.messages = {
  cli_missing = 'The LLeMbas CLI (lembas) is not installed: it is not on PATH and not in ~/.local/bin.\r\n'
    .. 'Install it with the command palette entry "LLeMbas: set up (CLI and IDE)",\r\n'
    .. 'or in a shell:  llembas-term-setup\r\n\r\n'
    .. 'If it is somewhere else: require("llembas").apply(config, { cli = "/path/to/lembas" })',
  cli_missing_short = 'The LLeMbas CLI (lembas) is still not found. Run "LLeMbas: set up (CLI and IDE)", or set the `cli` option.',
  ide_missing = 'LLeMbas IDE (llembas-ide) is not installed: it is not on PATH and not in ~/.local/bin.\r\n'
    .. 'Install it with the command palette entry "LLeMbas: set up (CLI and IDE)",\r\n'
    .. 'or in a shell:  llembas-term-setup',
  setup_missing = 'The set-up program (llembas-term-setup) is not beside this terminal. Install the LLeMbas CLI and LLeMbas IDE by their own installers.',
  cli_too_old = 'This LLeMbas CLI (%s) is too old to work with the terminal: it does not say what it can do.\r\n'
    .. 'Update it with:  lembas update\r\n\r\n'
    .. 'Until then, the key that opens the CLI itself works: %s.',
  contract_old = 'This LLeMbas CLI (%s) is from before the terminal was renamed LLeMbas TERM, and does not know it:\r\n'
    .. 'it speaks terminal contract %d, and LLeMbas TERM needs %d.\r\n'
    .. 'Update it with:  lembas update\r\n\r\n'
    .. 'Until then, the key that opens the CLI itself works: %s.',
  contract_old_short = 'This LLeMbas CLI is from before the terminal was renamed (terminal contract %d, and %d is needed): nothing it answers reaches this terminal. Update it with:  lembas update',
  old_config = 'Your configuration is still read from the old name: %s. Move it to %s.',
  display_missing = 'This LLeMbas CLI (%s) cannot be the terminal\'s display yet: that came in a newer one.\r\n'
    .. 'Update it with:  lembas update\r\n\r\n'
    .. 'Until then, the key that opens the CLI itself works: %s.',
  models_missing = 'This LLeMbas CLI (%s) does not list models for the terminal yet.\r\n' .. 'Update it with:  lembas update',
  models_failed = 'The models could not be read from the LLeMbas CLI. Are you logged in?  lembas login',
  ai_off = 'AI is off in this terminal: the LLeMbas keys do nothing. %s turns it on.',
  private = 'This pane is private: nothing of it is passed on. The question was sent alone.',
  password = 'The pane is asking for a password: nothing of it is passed on. The question was sent alone.',
  remote = 'LLeMbas works in local panes for now: this pane runs somewhere else.',
  write_failed = 'The terminal context could not be written (%s). The question was sent alone.',
  no_display = 'LLeMbas is not running in this tab: ask it something first.',
  display_unsure = 'Nothing was sent: the terminal could not see that LLeMbas still runs in its display.',
  cli_pane = 'This pane runs LLeMbas itself: type your question there.',
  nothing_waits = 'LLeMbas is not waiting for an answer.',
  answer_first = 'LLeMbas is waiting for an answer: allow or deny first (%s, %s).',
  asks = 'LLeMbas asks: %s  (%s allow, %s deny)',
  asks_cut = 'LLeMbas asks: %s  (more in the display; %s allow, %s deny)',
  asks_question = 'LLeMbas asks: %s  (answer on the ask line: a number, n to skip, or words)',
  answer_on_line = 'LLeMbas asks a question, not for an approval: answer it on the ask line (%s): a number, n to skip, or words.',
  ask_changed = 'LLeMbas asks something else now: read it, then answer again.',
  given_back = 'LLeMbas could not start',
  display_gone = 'LLeMbas ended before it could take the question',
  busy = 'LLeMbas is in the middle of a turn: stop it first, or wait.',
  new_next = 'The next question starts a new conversation.',
  model_set = 'model: %s',
  mode_set = 'mode: %s',
  private_on = 'This pane is now private: nothing of it is passed to LLeMbas, and its commands are not remembered.',
  private_off = 'This pane is no longer private.',
  switched = '%s %s',
  -- where a choice was kept: appended to what was said
  kept_here = '  ·  here',
  kept_everywhere = '  ·  everywhere',
  kept_session = '  ·  until the terminal closes (AI is off: the LLeMbas CLI is not asked to keep it)',
  remember_needs_cli = '  (remembering it needs a newer LLeMbas CLI:  lembas update)',
  remember_failed = '  (it could not be kept: the LLeMbas CLI refused; it holds until the terminal closes)',
  placed = 'Enter runs  ·  edit freely  ·  Ctrl+C dismisses',
  placed_first = 'A command from LLeMbas waits at your prompt: Enter runs it, Ctrl+C dismisses it.',
  forgot = "This directory's own settings are forgotten.",
  nothing_to_forget = 'This directory has no settings of its own.',
  width_set = 'display width: %s (from the next time the display opens)',
  settings_session = 'These hold until the terminal closes: remembering them needs a newer LLeMbas CLI (lembas update).',
  settings_about = 'What applies in this pane, and where each comes from. A choice made "here" is kept for this directory, '
    .. 'one made "everywhere" for this machine; the directory\'s own wins.',
  history_cleared = 'The command history of this terminal is cleared.',
  needs_terminal = 'This needs the terminal window itself; it does nothing here.',
}

return M
