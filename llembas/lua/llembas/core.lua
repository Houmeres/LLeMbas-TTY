-- LLeMbas TTY: the pure half of the LLeMbas layer.
--
-- Nothing in this file touches the terminal, the file system or a process:
-- every function takes plain values and returns plain values, so that all of
-- it can be tested without a terminal (llembas/tests/run.lua).
--
-- Written in the subset that Lua 5.1 (LuaJIT) and Lua 5.4 share: the terminal
-- embeds 5.4, the tests also run under LuaJIT.

local M = {}

M.CONTEXT_VERSION = 1

-- The oldest LLeMbas CLI that knows about terminals: it publishes the session
-- to the terminal, takes --terminal-context and /terminal-context, and has
-- `lembas complete --shell`. See M.cli_supports_terminal.
M.MIN_CLI_VERSION = '2.0.0-beta.18'

M.LIMITS = {
  max_blocks = 20, -- the most command blocks a context may carry
  total_bytes = 256 * 1024, -- the context file stays under this
  stale_seconds = 600, -- context files older than this are swept
  value_chars = 64, -- one value in the session bar
  title_chars = 80,
  question_bytes = 16 * 1024,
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

-- What the layer does when nothing is said. A person's own configuration
-- passes a table of the same shape to apply(); only what it names changes.
function M.defaults()
  return {
    enabled = true,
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
      new_session = { key = 'S', mods = 'CTRL|SHIFT' },
      resume = { key = 'O', mods = 'CTRL|SHIFT' },
      toggle_display = { key = 'D', mods = 'CTRL|SHIFT' },
      private = { key = 'H', mods = 'CTRL|SHIFT' },
      ide = { key = 'E', mods = 'CTRL|SHIFT' },
    },
    split = {
      direction = 'Right',
      size = 0.45,
    },
    new_session_in = 'split',
    context = {
      enabled = true,
      blocks = 5,
      output_lines = 200,
      output_bytes = 16 * 1024,
      screen_lines = 200,
      alt_screen = false,
    },
    autocomplete = false,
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

-- A value shown on one line: cleaned, trimmed, capped.
function M.one_line(text, max)
  local s = M.clean(text, false)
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

  local size = o.split.size
  if type(size) ~= 'number' or size ~= size or size <= 0 then
    size = d.split.size
  elseif size > 0.9 and size < 1 then
    size = 0.9
  end
  o.split.size = size
  local directions = { Right = true, Left = true, Top = true, Bottom = true }
  if not directions[o.split.direction] then
    warnings[#warnings + 1] = 'split.direction: expected Right, Left, Top or Bottom'
    o.split.direction = d.split.direction
  end
  if o.new_session_in ~= 'split' and o.new_session_in ~= 'tab' then
    warnings[#warnings + 1] = "new_session_in: expected 'split' or 'tab'"
    o.new_session_in = d.new_session_in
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

-- session_from_vars(user_vars) -> nil when the pane is not a LLeMbas pane,
-- else a table of cleaned values. Everything in user_vars was written by
-- whatever runs in the pane: it is text, and only ever shown as text.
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
  local ctx = get('lembas_context', 8)
  if ctx then
    local n = tonumber((ctx:gsub('%%$', '')))
    if n and n == n and n >= 0 and n <= 100 then
      s.context = math.floor(n + 0.5)
    end
  end
  return s
end

-- The session bar as a list of { text =, attention = } parts.
function M.bar_parts(session, fields, private)
  local parts = {}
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
function M.bar_items(session, fields, private)
  local parts = M.bar_parts(session, fields, private)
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

-- Does a pane of this tab wait for the person?
function M.tab_needs_person(panes)
  if type(panes) ~= 'table' then
    return false
  end
  for _, p in ipairs(panes) do
    local s = M.session_from_vars(p.user_vars)
    if s and s.state == 'asking' then
      return true
    end
  end
  return false
end

-- The title of a tab that waits for the person, or nil for "leave the tab to
-- the terminal". tab: { tab_index, tab_title, active_pane = { title }, panes }.
function M.tab_title(tab, opts)
  if type(tab) ~= 'table' or not M.tab_needs_person(tab.panes) then
    return nil
  end
  opts = opts or {}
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

-- Which pane of a tab runs LLeMbas. panes: a list of { pane_id =, user_vars = }.
-- Prefers one that is not `except` (the pane the person is in).
function M.find_session_pane(panes, except)
  local found
  for _, p in ipairs(panes or {}) do
    if M.session_from_vars(p.user_vars) then
      if p.pane_id ~= except then
        return p.pane_id
      end
      found = found or p.pane_id
    end
  end
  return found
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
-- A block is a command line (an Input zone) that was run, with the output
-- that followed it. The line still being typed (the last Input zone, with
-- nothing after it) is not a block. The exit status is null: the terminal
-- does not tell the layer.
function M.blocks_from_zones(zones, text_of, limits)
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
    command = M.tail(command, 50, 4096)
    local out = {}
    for _, z in ipairs(g.outputs) do
      out[#out + 1] = text_of(z) or ''
    end
    local output = M.clean(table.concat(out, '\n'), true)
    output = output:gsub('%s+$', '')
    output = M.tail(output, limits.output_lines, limits.output_bytes)
    blocks[#blocks + 1] = { command = command, exit = M.null, output = output }
  end
  return blocks
end

M.CONTEXT_KEYS = { 'version', 'pane', 'cwd', 'shell', 'blocks', 'screen', 'command', 'exit', 'output' }

-- context(args) -> the table that becomes the context file.
--   args: { pane = <int>, cwd = <string>|nil, shell = <string>|nil,
--           blocks = <list>, screen = <string>|nil }
-- `screen` is only kept when there is no block (a shell with no integration).
function M.context(args)
  local blocks = args.blocks or M.array({})
  local ctx = {
    version = M.CONTEXT_VERSION,
    pane = args.pane,
    cwd = args.cwd or '',
    blocks = blocks,
  }
  if args.shell then
    ctx.shell = args.shell
  end
  if #blocks == 0 and type(args.screen) == 'string' and args.screen ~= '' then
    ctx.screen = args.screen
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

-- THE capability check, in one place: does this LLeMbas CLI know about
-- terminals (publishes its session, takes a terminal context, completes a
-- shell line)? Today that is read from its version; when the CLI names a
-- capability, this is the one function to change.
--   version_text: what `lembas --version` printed
-- Returns true, false, or nil when it cannot tell (then the layer tries).
function M.cli_supports_terminal(version_text)
  local cmp = M.compare_versions(version_text, M.MIN_CLI_VERSION)
  if cmp == nil then
    return nil
  end
  return cmp >= 0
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

-- The choices of the "resume a session" list from what
-- `lembas sessions --json` printed, already decoded: a list of objects with
-- at least an `id`. nil when it is not that (an older CLI prints plain text).
function M.session_choices(decoded)
  if type(decoded) ~= 'table' then
    return nil
  end
  local list = decoded
  if type(decoded.sessions) == 'table' then
    list = decoded.sessions
  end
  local choices = {}
  for _, s in ipairs(list) do
    if type(s) == 'table' and M.is_session_id(s.id) then
      local parts = {}
      local title = type(s.title) == 'string' and M.one_line(s.title, M.LIMITS.title_chars) or ''
      parts[1] = title ~= '' and title or s.id
      if type(s.model) == 'string' and s.model ~= '' then
        parts[#parts + 1] = M.one_line(s.model, 48)
      end
      if type(s.root) == 'string' and s.root ~= '' then
        parts[#parts + 1] = M.one_line(s.root, 64)
      end
      choices[#choices + 1] = { id = s.id, label = table.concat(parts, '  ·  ') }
    end
  end
  if #choices == 0 then
    return nil
  end
  return choices
end

-- A session id goes onto a command line as one argument; still, only what
-- looks like an id is passed on.
function M.is_session_id(id)
  return type(id) == 'string' and #id > 0 and #id <= 128 and id:match('^[%w][%w%._:%-]*$') ~= nil
end

----------------------------------------------------------------------------
-- Words

-- The program that installs what is missing (llembas/setup/llembas-tty-setup, beside the
-- terminal's own binaries).
M.SETUP_NAME = 'llembas-tty-setup'

M.messages = {
  cli_missing = 'The LLeMbas CLI (lembas) is not installed: it is not on PATH and not in ~/.local/bin.\r\n'
    .. 'Install it with the command palette entry "LLeMbas: set up (CLI and IDE)",\r\n'
    .. 'or in a shell:  llembas-tty-setup\r\n\r\n'
    .. 'If it is somewhere else: require("llembas").apply(config, { cli = "/path/to/lembas" })',
  cli_missing_short = 'The LLeMbas CLI (lembas) is still not found. Run "LLeMbas: set up (CLI and IDE)", or set the `cli` option.',
  ide_missing = 'LLeMbas IDE (llembas-ide) is not installed: it is not on PATH and not in ~/.local/bin.\r\n'
    .. 'Install it with the command palette entry "LLeMbas: set up (CLI and IDE)",\r\n'
    .. 'or in a shell:  llembas-tty-setup',
  setup_missing = 'The set-up program (llembas-tty-setup) is not beside this terminal. Install the LLeMbas CLI and LLeMbas IDE by their own installers.',
  cli_too_old = 'This LLeMbas CLI is too old to work with the terminal: it is %s, and %s or newer is needed.\r\n'
    .. 'Update it with:  lembas update',
  private = 'This pane is private: nothing of it is passed on. The question was sent alone.',
  password = 'The pane is asking for a password: nothing of it is passed on. The question was sent alone.',
  remote = 'LLeMbas works in local panes for now: this pane runs somewhere else.',
  write_failed = 'The terminal context could not be written (%s). The question was sent alone.',
  no_session_pane = 'There is no LLeMbas pane in this tab.',
  private_on = 'This pane is now private: nothing of it is passed to LLeMbas.',
  private_off = 'This pane is no longer private.',
}

return M
