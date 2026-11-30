local core = require("legendaryos.core")
local errors = require("legendaryos.errors")

local M = {}
local handlers = {}
local names = {}
for n, v in pairs(core.signals) do
  names[v] = n
end

local function signo(s)
  if type(s) == "number" then
    return s
  end
  local n = core.signals[tostring(s):upper():gsub("^SIG", "")]
  if not n then
    errors.throw("sig", "nieznany sygnał: " .. tostring(s))
  end
  return n
end

M.names = core.signals

--- on("TERM", fn): fn(nazwa) wywoła się przy najbliższym poll()/sleep().
function M.on(name, fn)
  local n = signo(name)
  assert(core.signal_catch(n))
  handlers[n] = handlers[n] or {}
  table.insert(handlers[n], fn)
end

--- catch("USR1"): tylko zbieraj; odbierz przez poll().
function M.catch(name)
  assert(core.signal_catch(signo(name)))
end

function M.ignore(name)
  assert(core.signal_ignore(signo(name)))
end

function M.reset(name)
  local n = signo(name)
  handlers[n] = nil
  assert(core.signal_default(n))
end

--- poll() -> lista nazw złapanych od ostatniego razu; uruchamia zarejestrowane handlery.
function M.poll()
  local got = {}
  for _, n in ipairs(core.signal_poll()) do
    local name = names[n] or tostring(n)
    got[#got + 1] = name
    for _, h in ipairs(handlers[n] or {}) do
      h(name)
    end
  end
  return got
end

--- send(pid, "TERM")
function M.send(pid, name)
  local ok, msg = core.kill(pid, name and signo(name) or nil)
  if not ok then
    errors.throw("sig", ("kill %d: %s"):format(pid, msg), { pid = pid })
  end
end

--- sleep(sekundy) -> true gdy przespano całość, false gdy przerwał złapany sygnał (handlery już wykonane).
function M.sleep(secs)
  local done = core.sleep(secs)
  M.poll()
  return done
end

return M
