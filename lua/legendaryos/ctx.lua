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

--- retry(fn, opts) -> wyniki fn. Ponawia fn(próba) po błędzie.
-- opts: tries=3, delay=1 (s), backoff=2 (mnożnik), max_delay, jitter=0 (0..1, losowe rozrzucenie opóźnienia),
--       retry_if=function(err, próba) -> bool (domyślnie ponawia wszystko), on_retry=function(err, próba, opóźnienie).
-- Błędów "exit" i przerwania (Ctrl-C) nigdy nie ponawia; po ostatniej próbie rzuca ostatni błąd.
function M.retry(fn, opts)
  opts = opts or {}
  local tries = opts.tries or 3
  local delay = opts.delay or 1
  local backoff = opts.backoff or 2
  local jitter = opts.jitter or 0
  local sleep = opts.sleep or require("legendaryos.sig").sleep
  local attempt = 0
  while true do
    attempt = attempt + 1
    local r = table.pack(pcall(fn, attempt))
    if r[1] then
      return table.unpack(r, 2, r.n)
    end
    local err = r[2]
    local interrupted = type(err) == "string" and err:find("interrupted!", 1, true)
    if errors.is(err, "exit") or interrupted or attempt >= tries or (opts.retry_if and not opts.retry_if(err, attempt)) then
      error(err, 0)
    end
    local wait = delay
    if jitter > 0 then
      wait = wait * (1 + (math.random() * 2 - 1) * jitter)
    end
    if opts.on_retry then
      opts.on_retry(err, attempt, wait)
    end
    if sleep(wait) == false then
      error(err, 0) -- sen przerwany sygnałem: nie ponawiaj
    end
    delay = delay * backoff
    if opts.max_delay then
      delay = math.min(delay, opts.max_delay)
    end
  end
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
  local debug_on = errors.debug_enabled()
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
      io.stderr:write(progname(), ": ", errors.format(e, { traceback = res.tb }), "\n")
      code = (errors.is(e) and type(e.code) == "number" and e.code ~= 0) and e.code or 1
    end
  end
  io.stderr:flush()
  os.exit(code, true)
end

return M
