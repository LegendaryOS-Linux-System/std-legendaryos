local M = {}

local Error = {}
Error.__index = Error
Error.__tostring = function(e)
  return e.message
end

--- Numery errno (Linux) potrzebne w kodzie skryptów.
M.errno = {
  EPERM = 1, ENOENT = 2, EINTR = 4, EIO = 5, EAGAIN = 11, EWOULDBLOCK = 11, EACCES = 13,
  EBUSY = 16, EEXIST = 17, EXDEV = 18, ENOTDIR = 20, EISDIR = 21, EINVAL = 22, EPIPE = 32,
  ENOTEMPTY = 39, ETIMEDOUT = 110,
}

--- Czy włączony jest tryb debugowania (LEGENDARY_DEBUG=1)? Wtedy błędy niosą traceback.
local function debug_on()
  local v = os.getenv("LEGENDARY_DEBUG")
  return v ~= nil and v ~= "" and v ~= "0" and v ~= "false"
end
M.debug_enabled = debug_on

function M.new(kind, message, fields)
  local e = setmetatable(fields or {}, Error)
  e.kind = kind
  e.message = message
  if e.traceback == nil and debug_on() then
    e.traceback = (debug.traceback("", 3):gsub("^\n", ""))
  end
  return e
end

--- Rzuca ustrukturyzowany błąd.
function M.throw(kind, message, fields)
  error(M.new(kind, message, fields), 0)
end

--- Czy `v` jest błędem biblioteki (opcjonalnie danego rodzaju)?
function M.is(v, kind)
  return getmetatable(v) == Error and (kind == nil or v.kind == kind)
end

--- assert z rodzajem: errors.assert(cond, "config", "brak klucza", {key = k}) -> cond
function M.assert(v, kind, message, fields)
  if not v then
    M.throw(kind, message or "asercja nie powiodła się", fields)
  end
  return v
end

--- wrap(err, "kontekst"): nowy błąd tego samego rodzaju z dopisanym kontekstem i polem `cause`.
function M.wrap(err, context, fields)
  local e = M.new(M.is(err) and err.kind or "error", context .. ": " .. tostring(err), fields)
  e.cause = err
  if M.is(err) then
    e.code = e.code or err.code
  end
  return e
end

--- Pierwotna przyczyna łańcucha wrap().
function M.root_cause(err)
  while M.is(err) and err.cause ~= nil do
    err = err.cause
  end
  return err
end

--- try(fn, ...) -> wynik | nil, błąd. Zamiast pcall, gdy chcesz stylu `nil, err`.
function M.try(fn, ...)
  local r = table.pack(pcall(fn, ...))
  if r[1] then
    return table.unpack(r, 2, r.n)
  end
  return nil, r[2]
end

--- catch(fn, {proc = function(e) ... end, _ = function(e) ... end}): obsługa błędów wg rodzaju.
-- Rodzaj bez handlera jest rzucany dalej; `_` łapie wszystko pozostałe (także zwykłe błędy Lua).
function M.catch(fn, handlers)
  local r = table.pack(pcall(fn))
  if r[1] then
    return table.unpack(r, 2, r.n)
  end
  local err = r[2]
  local h = (M.is(err) and handlers[err.kind]) or handlers._
  if not h then
    error(err, 0)
  end
  return h(err)
end

--- finally(fn, cleanup): uruchamia cleanup zawsze, błąd z fn ma pierwszeństwo.
function M.finally(fn, cleanup)
  local r = table.pack(pcall(fn))
  local ok2, err2 = pcall(cleanup)
  if not r[1] then
    error(r[2], 0)
  end
  if not ok2 then
    error(err2, 0)
  end
  return table.unpack(r, 2, r.n)
end

local function scalar_fields(e)
  local keys = {}
  for k, v in pairs(e) do
    local t = type(v)
    if k ~= "message" and k ~= "kind" and k ~= "traceback" and k ~= "cause"
        and (t == "string" or t == "number" or t == "boolean" or (t == "table" and k == "argv")) then
      if not (t == "string" and #v > 80) then
        keys[#keys + 1] = k
      end
    end
  end
  table.sort(keys)
  local parts = {}
  for _, k in ipairs(keys) do
    local v = e[k]
    if type(v) == "table" then
      v = table.concat(v, " ")
    end
    parts[#parts + 1] = k .. "=" .. tostring(v)
  end
  return table.concat(parts, " ")
end

--- format(err, {debug=nil, traceback=nil}) -> tekst do wypisania.
-- W trybie debug (LEGENDARY_DEBUG=1 albo opts.debug=true) dopisuje pola błędu, łańcuch przyczyn i traceback.
function M.format(e, opts)
  opts = opts or {}
  local dbg = opts.debug
  if dbg == nil then
    dbg = debug_on()
  end
  local out = { tostring(e) }
  if dbg then
    if M.is(e) then
      local f = scalar_fields(e)
      out[#out + 1] = ("  [kind=%s%s]"):format(e.kind, f ~= "" and (" " .. f) or "")
      local c = e.cause
      while c ~= nil do
        out[#out + 1] = "  caused by: " .. tostring(c)
        c = M.is(c) and c.cause or nil
      end
    end
    local tb = (M.is(e) and e.traceback) or opts.traceback
    if tb and tb ~= "" then
      out[#out + 1] = (tb:gsub("^\n", ""))
    end
  end
  return table.concat(out, "\n")
end

M.Error = Error
return M
