local errors = require("legendaryos.errors")
local fs = require("legendaryos.fs")
local env = require("legendaryos.env")
local core = require("legendaryos.core")

local M = {}

--- with_dir(dir, fn): chdir na czas fn, zawsze wraca (także po błędzie).
function M.with_dir(dir, fn)
  local old = fs.cwd()
  fs.chdir(dir)
  return errors.finally(function()
    return fn(dir)
  end, function()
    fs.chdir(old)
  end)
end

--- with_env({FOO="x", BAR=false}, fn): zmienne tylko na czas fn (false/nil = usuń).
function M.with_env(vars, fn)
  local saved = {}
  for k, v in pairs(vars) do
    saved[k] = env.get(k) or false
    if v == false then
      env.unset(k)
    else
      env.set(k, v)
    end
  end
  return errors.finally(fn, function()
    for k, old in pairs(saved) do
      if old == false then
        env.unset(k)
      else
        env.set(k, old)
      end
    end
  end)
end

--- scope(function(defer) ... end): odpowiednik `defer` z Go; wykonane w kolejności LIFO.
function M.scope(fn)
  local stack = {}
  local function defer(f)
    stack[#stack + 1] = f
  end
  local function unwind()
    local first_err
    for i = #stack, 1, -1 do
      local ok, e = pcall(stack[i])
      if not ok and first_err == nil then
        first_err = e
      end
    end
    if first_err ~= nil then
      error(first_err, 0)
    end
  end
  return errors.finally(function()
    return fn(defer)
  end, unwind)
end

--- closer(fn) do `local _ <close> = ctx.closer(function() ... end)` (natywne w Lua 5.4+).
function M.closer(fn)
  return setmetatable({}, { __close = function() fn() end })
end

--- exit(kod): kończy skrypt PO wykonaniu sprzątania (rzuca specjalny błąd łapany przez main).
function M.exit(code)
  errors.throw("exit", "exit " .. tostring(code or 0), { code = code or 0 })
end

local function progname()
  local a0 = arg and arg[0] or "lua"
  return (a0:match("[^/]+$")) or a0
end

--- main(fn): punkt wejścia skryptu. fn(args) może zwrócić kod wyjścia.
-- Błędy drukuje czysto ("prog: komunikat"), a kod wyjścia dziedziczy po nieudanym poleceniu.
-- LEGENDARY_DEBUG=1 dodaje traceback.
function M.main(fn)
  local args = {}
  for i = 1, #(arg or {}) do
    args[i] = arg[i]
  end
  local debug_on = core.getenv("LEGENDARY_DEBUG") ~= nil
  local ok, res = xpcall(fn, function(e)
    if debug_on then
      return { e = e, tb = debug.traceback("", 2) }
    end
    return { e = e }
  end, args)
  io.stdout:flush()
  local code = 0
  if ok then
    if type(res) == "number" then
      code = math.floor(res)
    end
  else
    local e = res.e
    if errors.is(e, "exit") then
      code = e.code
    elseif type(e) == "string" and e:find("interrupted!", 1, true) then
      io.stderr:write("\n")
      code = 130
    else
      local msg = tostring(e)
      io.stderr:write(progname(), ": ", msg, "\n")
      if res.tb then
        io.stderr:write(res.tb, "\n")
      end
      code = (errors.is(e) and type(e.code) == "number" and e.code ~= 0) and e.code or 1
    end
  end
  io.stderr:flush()
  os.exit(code, true)
end

return M
