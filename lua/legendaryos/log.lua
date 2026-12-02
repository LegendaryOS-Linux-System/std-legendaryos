local core = require("legendaryos.core")

local M = {}
local LEVELS = { debug = 1, info = 2, warn = 3, error = 4, silent = 5 }
local COLORS = { debug = "2", info = "32", warn = "33", error = "31" }

local function time_setting(v)
  if v == nil or v == "" or v == "0" or v == "false" then
    return false
  elseif v == "1" or v == "true" or v == "iso" then
    return "iso"
  end
  return v -- własny format strftime
end

local state = {
  level = LEVELS[core.getenv("LEGENDARY_LOG") or "info"] or LEVELS.info,
  format = core.getenv("LEGENDARY_LOG_FORMAT") == "json" and "json" or "text",
  time = time_setting(core.getenv("LEGENDARY_LOG_TIME")),
  stream = io.stderr, -- dowolny obiekt z :write(...); false = nie pisz na ekran
  file = nil,
  color = nil,
}

local function use_color()
  if state.color ~= nil then
    return state.color
  end
  return state.stream == io.stderr and core.isatty(2) and core.getenv("NO_COLOR") == nil
end

local function stamp()
  local t = require("legendaryos.time")
  local now = core.realtime()
  if not state.time or state.time == "iso" or state.format == "json" then
    return t.iso(now, { ms = true })
  end
  return t.format(now, state.time)
end

local function render_text(level, msg, fields, colored, force_time)
  local tag = level:upper()
  if colored then
    tag = "\27[" .. COLORS[level] .. "m" .. tag .. "\27[0m"
  end
  local line = tag .. " " .. msg
  if state.time or force_time then
    line = stamp() .. " " .. line
  end
  local keys = {}
  for k in pairs(fields) do
    keys[#keys + 1] = k
  end
  if #keys > 0 then
    table.sort(keys)
    local kv = {}
    for _, k in ipairs(keys) do
      kv[#kv + 1] = tostring(k) .. "=" .. tostring(fields[k])
    end
    line = line .. "  " .. table.concat(kv, " ")
  end
  return line
end

local function render_json(level, msg, fields)
  local json = require("legendaryos.json")
  local parts = {
    '"time":' .. json.encode(stamp()),
    '"level":' .. json.encode(level),
    '"msg":' .. json.encode(msg),
  }
  local keys = {}
  for k in pairs(fields) do
    keys[#keys + 1] = k
  end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  for _, k in ipairs(keys) do
    parts[#parts + 1] = json.encode(tostring(k)) .. ":" .. json.encode(fields[k])
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

local function emit(level, fields, fmt, ...)
  if LEVELS[level] < state.level then
    return
  end
  local msg = select("#", ...) > 0 and string.format(fmt, ...) or tostring(fmt)
  if state.stream then
    local line
    if state.format == "json" then
      line = render_json(level, msg, fields)
    else
      line = render_text(level, msg, fields, use_color())
    end
    state.stream:write(line, "\n")
  end
  if state.file then
    local line
    if state.format == "json" then
      line = render_json(level, msg, fields)
    else
      line = render_text(level, msg, fields, false, true) -- w pliku zawsze ze znacznikiem czasu
    end
    state.file:write(line, "\n")
    state.file:flush()
  end
end

local function make(fields)
  local lg = {}
  for level in pairs(COLORS) do
    lg[level] = function(...)
      emit(level, fields, ...)
    end
  end
  --- with({klucz = wartość}): logger z dodatkowymi polami (w trybie json — osobne klucze).
  lg.with = function(extra)
    local merged = {}
    for k, v in pairs(fields) do
      merged[k] = v
    end
    for k, v in pairs(extra) do
      merged[k] = v
    end
    return make(merged)
  end
  return lg
end

local root = make({})
for level in pairs(COLORS) do
  M[level] = root[level]
end
M.with = root.with

function M.level(name)
  assert(LEVELS[name], "log.level: nieznany poziom " .. tostring(name))
  state.level = LEVELS[name]
end

function M.get_level()
  for n, v in pairs(LEVELS) do
    if v == state.level then
      return n
    end
  end
end

--- format("text" | "json")
function M.format(name)
  assert(name == "text" or name == "json", "log.format: text albo json")
  state.format = name
end

--- timestamps(true | false | "strftime-format")
function M.timestamps(v)
  state.time = time_setting(v == true and "iso" or (v == false and "" or v))
end

--- stream(obiekt_z_write | false): dokąd pisać (domyślnie io.stderr); false wyłącza zapis na ekran.
function M.stream(s)
  state.stream = s
end

--- file(sciezka, {append = true}): dodatkowo zapisuj do pliku (bez kolorów). file(nil) zamyka plik.
function M.file(p, opts)
  M.close()
  if p == nil then
    return
  end
  local f, msg = io.open(p, (opts and opts.append == false) and "w" or "a")
  if not f then
    require("legendaryos.errors").throw("log", "log.file " .. p .. ": " .. tostring(msg), { path = p })
  end
  state.file = f
end

function M.close()
  if state.file then
    state.file:close()
    state.file = nil
  end
end

--- configure{level=, format=, time=, file=, stream=, color=}
function M.configure(o)
  if o.level then M.level(o.level) end
  if o.format then M.format(o.format) end
  if o.time ~= nil then M.timestamps(o.time) end
  if o.stream ~= nil then state.stream = o.stream end
  if o.color ~= nil then state.color = o.color end
  if o.file ~= nil then M.file(o.file or nil, o) end
end

do
  local f = core.getenv("LEGENDARY_LOG_FILE")
  if f and f ~= "" then
    pcall(M.file, f)
  end
end

return M
