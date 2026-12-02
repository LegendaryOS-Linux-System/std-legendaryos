local core = require("legendaryos.core")
local errors = require("legendaryos.errors")

--- Informacje o systemie i użytkownikach (Linux).
local M = {}

function M.uname()
  return core.uname()
end

function M.hostname()
  return core.uname().nodename
end

--- Liczba procesorów logicznych.
function M.cpu_count()
  return core.ncpu()
end

function M.pid()
  return core.getpid()
end

function M.uid()
  return core.getuid()
end

function M.is_root()
  return core.getuid() == 0
end

--- user(uid | nazwa) -> {name, uid, gid, gecos, dir, shell} | nil
function M.user(who)
  local u, msg = core.getpw(who)
  if u == nil and msg then
    errors.throw("sys", "user: " .. msg, { who = who })
  end
  return u
end

--- group(gid | nazwa) -> {name, gid, members} | nil
function M.group(who)
  local g, msg = core.getgr(who)
  if g == nil and msg then
    errors.throw("sys", "group: " .. msg, { who = who })
  end
  return g
end

--- whoami() -> nazwa bieżącego użytkownika
function M.whoami()
  local u = M.user(core.getuid())
  return u and u.name or tostring(core.getuid())
end

--- home() -> katalog domowy ($HOME albo z /etc/passwd)
function M.home()
  local h = core.getenv("HOME")
  if h and h ~= "" then
    return h
  end
  local u = M.user(core.getuid())
  return u and u.dir or nil
end

--- uid_of("www-data") / gid_of("staff") -> liczba (przyjmuje też liczby); błąd gdy nie ma takiego
function M.uid_of(who)
  if type(who) == "number" then return who end
  local u = M.user(who)
  if not u then errors.throw("sys", "nie ma użytkownika: " .. tostring(who), { who = who }) end
  return u.uid
end

function M.gid_of(who)
  if type(who) == "number" then return who end
  local g = M.group(who)
  if not g then errors.throw("sys", "nie ma grupy: " .. tostring(who), { who = who }) end
  return g.gid
end

local function read_proc(p)
  local f = io.open(p, "r")
  if not f then
    errors.throw("sys", "nie można odczytać " .. p .. " (system bez /proc?)", { path = p })
  end
  local s = f:read("a")
  f:close()
  return s
end

--- uptime() -> sekundy od startu systemu
function M.uptime()
  return tonumber(read_proc("/proc/uptime"):match("^(%S+)"))
end

--- loadavg() -> {1 min, 5 min, 15 min}
function M.loadavg()
  local a, b, c = read_proc("/proc/loadavg"):match("^(%S+)%s+(%S+)%s+(%S+)")
  return { tonumber(a), tonumber(b), tonumber(c) }
end

--- meminfo() -> tabela w bajtach: {total, free, available, buffers, cached, swap_total, swap_free}
function M.meminfo()
  local raw = {}
  for k, v in read_proc("/proc/meminfo"):gmatch("(%S+):%s+(%d+)") do
    raw[k] = tonumber(v) * 1024
  end
  return {
    total = raw.MemTotal, free = raw.MemFree, available = raw.MemAvailable,
    buffers = raw.Buffers, cached = raw.Cached, swap_total = raw.SwapTotal, swap_free = raw.SwapFree,
  }
end

return M
