local core = require("legendaryos.core")
local errors = require("legendaryos.errors")

local M = {}

local function terr(msg, fields)
  errors.throw("time", msg, fields)
end

function M.now()
  return core.realtime()
end

function M.monotonic()
  return core.monotonic()
end

--- sleep(sekundy) -> true gdy przespano całość, false gdy przerwał złapany sygnał.
function M.sleep(secs)
  return require("legendaryos.sig").sleep(secs)
end

-- Na czas fn ustawia $TZ (np. "Europe/Warsaw" albo "CET-1CEST"); potem przywraca.
local function with_tz(tz, fn)
  if not tz then
    return fn()
  end
  local old = core.getenv("TZ")
  core.setenv("TZ", tz)
  local r = table.pack(pcall(fn))
  if old then
    core.setenv("TZ", old)
  else
    core.unsetenv("TZ")
  end
  if not r[1] then
    error(r[2], 0)
  end
  return table.unpack(r, 2, r.n)
end

-- %f = mikrosekundy, %L = milisekundy, %N = nanosekundy (jak w GNU date)
local function expand_frac(fmt, ts)
  local frac = ts - math.floor(ts)
  return (fmt:gsub("%%(.)", function(c)
    if c == "f" then
      return string.format("%06d", math.floor(frac * 1e6))
    elseif c == "L" then
      return string.format("%03d", math.floor(frac * 1e3))
    elseif c == "N" then
      return string.format("%09d", math.floor(frac * 1e9))
    elseif c == "%" then
      return "%%"
    end
  end))
end

--- format(ts, fmt, {utc=false, tz=nil}) -> napis (strftime). ts=nil => teraz.
function M.format(ts, fmt, opts)
  opts = opts or {}
  ts = ts or core.realtime()
  fmt = expand_frac(fmt or "%Y-%m-%d %H:%M:%S", ts)
  local s, msg = with_tz(opts.tz, function()
    return core.strftime(fmt, ts, opts.utc or false)
  end)
  if not s then
    terr("format: " .. tostring(msg))
  end
  return s
end

--- parse(napis, fmt, {utc=false, tz=nil, partial=false}) -> ts. Błąd, gdy napis nie pasuje całkowicie.
function M.parse(s, fmt, opts)
  opts = opts or {}
  local ts, rest = with_tz(opts.tz, function()
    return core.strptime(s, fmt, opts.utc or false)
  end)
  if not ts then
    terr(("parse '%s' wg '%s': %s"):format(s, fmt, tostring(rest)), { input = s, format = fmt })
  end
  if tonumber(rest) ~= 0 and not opts.partial then
    terr(("parse '%s' wg '%s': niesparsowany ogon (%s bajtów)"):format(s, fmt, rest), { input = s, format = fmt })
  end
  return ts
end

function M.try_parse(s, fmt, opts)
  return errors.try(M.parse, s, fmt, opts)
end

--- fields(ts, opts) -> {year, month, day, hour, min, sec, wday (1=niedziela), yday, isdst, gmtoff, zone}
function M.fields(ts, opts)
  opts = opts or {}
  local f, msg = with_tz(opts.tz, function()
    return core.time_fields(ts or core.realtime(), opts.utc or false)
  end)
  if not f then
    terr("fields: " .. tostring(msg))
  end
  return f
end

--- make({year, month, day, hour, min, sec}, opts) -> ts; pola poza zakresem są normalizowane.
function M.make(f, opts)
  opts = opts or {}
  local ts, msg = with_tz(opts.tz, function()
    return core.time_make(f, opts.utc or false)
  end)
  if not ts then
    terr("make: " .. tostring(msg))
  end
  return ts
end

--- iso(ts, {utc=false, tz=nil, ms=false}) -> "2026-12-01T10:00:00+01:00" (albo "...Z" przy utc)
function M.iso(ts, opts)
  opts = opts or {}
  ts = ts or core.realtime()
  local f = M.fields(ts, opts)
  local base = M.format(ts, "%Y-%m-%dT%H:%M:%S", opts)
  if opts.ms then
    base = base .. string.format(".%03d", math.floor((ts - math.floor(ts)) * 1000))
  end
  if opts.utc then
    return base .. "Z"
  end
  local off = f.gmtoff
  local sign = off < 0 and "-" or "+"
  off = math.abs(off)
  return string.format("%s%s%02d:%02d", base, sign, off // 3600, (off % 3600) // 60)
end

--- parse_iso("2026-12-01"), ("2026-12-01T10:00[:00[.123]][Z|+01:00]") -> ts (bez strefy: czas lokalny, chyba że opts.utc)
function M.parse_iso(s, opts)
  opts = opts or {}
  local y, mo, d, rest = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)(.*)$")
  if not y then
    terr("parse_iso: zły format daty: " .. s, { input = s })
  end
  local h, mi, sec, frac, zone = 0, 0, 0, 0, nil
  if rest ~= "" then
    local hh, mm, r2 = rest:match("^[T ](%d%d):(%d%d)(.*)$")
    if not hh then
      terr("parse_iso: zły format czasu: " .. s, { input = s })
    end
    h, mi, rest = tonumber(hh), tonumber(mm), r2
    local ss, r3 = rest:match("^:(%d%d)(.*)$")
    if ss then
      sec, rest = tonumber(ss), r3
      local fr, r4 = rest:match("^[%.,](%d+)(.*)$")
      if fr then
        frac, rest = tonumber("0." .. fr), r4
      end
    end
    if rest == "Z" or rest == "z" then
      zone = 0
    elseif rest ~= "" then
      local sg, zh, zm = rest:match("^([+-])(%d%d):?(%d%d)$")
      if not sg then
        sg, zh = rest:match("^([+-])(%d%d)$")
        zm = "00"
      end
      if not sg then
        terr("parse_iso: zła strefa czasowa: " .. s, { input = s })
      end
      zone = (tonumber(zh) * 3600 + tonumber(zm) * 60) * (sg == "-" and -1 or 1)
    end
  end
  local f = { year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = h, min = mi, sec = sec }
  local ts
  if zone then
    ts = M.make(f, { utc = true }) - zone
  else
    ts = M.make(f, opts)
  end
  return frac ~= 0 and ts + frac or ts
end

--- add(ts, {years, months, days, weeks, hours, minutes, seconds}, opts) -> ts (czas ścienny, uwzględnia DST).
-- Dzień miesiąca poza zakresem jest normalizowany jak w mktime (31 stycznia + 1 miesiąc = 3 marca).
function M.add(ts, spec, opts)
  local f = M.fields(ts, opts)
  local frac = ts - math.floor(ts)
  f.year = f.year + (spec.years or 0)
  f.month = f.month + (spec.months or 0)
  f.day = f.day + (spec.days or 0) + 7 * (spec.weeks or 0)
  f.hour = f.hour + (spec.hours or 0)
  f.min = f.min + (spec.minutes or 0)
  f.sec = f.sec + (spec.seconds or 0)
  return M.make(f, opts) + frac
end

function M.diff(a, b)
  return a - b
end

--- start_of(ts, "hour"|"day"|"week"|"month"|"year", opts) -> ts (tydzień zaczyna się w poniedziałek)
function M.start_of(ts, unit, opts)
  local f = M.fields(ts, opts)
  local r = { year = f.year, month = f.month, day = f.day, hour = f.hour, min = f.min, sec = f.sec }
  if unit == "year" then
    r.month, r.day, r.hour, r.min, r.sec = 1, 1, 0, 0, 0
  elseif unit == "month" then
    r.day, r.hour, r.min, r.sec = 1, 0, 0, 0
  elseif unit == "week" then
    r.day = r.day - (f.wday + 5) % 7
    r.hour, r.min, r.sec = 0, 0, 0
  elseif unit == "day" then
    r.hour, r.min, r.sec = 0, 0, 0
  elseif unit == "hour" then
    r.min, r.sec = 0, 0
  else
    terr("start_of: nieznana jednostka: " .. tostring(unit))
  end
  return M.make(r, opts)
end

function M.is_leap(y)
  return (y % 4 == 0 and y % 100 ~= 0) or y % 400 == 0
end

function M.days_in_month(y, m)
  local d = { 31, M.is_leap(y) and 29 or 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
  return d[m]
end

function M.date(ts, opts)
  return M.format(ts, "%Y-%m-%d", opts)
end

function M.clock(ts, opts)
  return M.format(ts, "%H:%M:%S", opts)
end

--- duration(sekundy) -> "350ms", "12s", "1.5s", "2m05s", "1h02m03s", "2d03h04m05s"
function M.duration(secs)
  local neg = secs < 0
  secs = math.abs(secs)
  local out
  if secs < 1 then
    out = string.format("%dms", math.floor(secs * 1000 + 0.5))
  elseif secs < 60 then
    out = (string.format("%.1f", secs):gsub("%.0$", "")) .. "s"
  else
    local n = math.floor(secs + 0.5)
    local d, h, m, s = n // 86400, (n % 86400) // 3600, (n % 3600) // 60, n % 60
    local parts = {}
    local function add(v, unit)
      parts[#parts + 1] = (#parts == 0) and (v .. unit) or string.format("%02d%s", v, unit)
    end
    if d > 0 then add(d, "d") end
    if d > 0 or h > 0 then add(h, "h") end
    add(m, "m")
    add(s, "s")
    out = table.concat(parts)
  end
  return (neg and "-" or "") .. out
end

local UNITS = { ms = 0.001, s = 1, m = 60, h = 3600, d = 86400, w = 604800 }

--- parse_duration("1h30m", "1.5h", "250ms", "90") -> sekundy (liczba bez jednostki = sekundy)
function M.parse_duration(s)
  local total, pos, n = 0, 1, #s
  local seen = false
  while pos <= n do
    local _, e, num, unit = s:find("^%s*([%d%.]+)%s*(%a*)%s*", pos)
    if not e then
      terr("parse_duration: nie rozumiem '" .. s .. "'", { input = s })
    end
    unit = unit == "" and "s" or unit
    local mult = UNITS[unit]
    if not mult or not tonumber(num) then
      terr("parse_duration: zła jednostka lub liczba w '" .. s .. "'", { input = s })
    end
    total = total + tonumber(num) * mult
    seen = true
    pos = e + 1
  end
  if not seen then
    terr("parse_duration: pusty napis", { input = s })
  end
  return total
end

--- measure(fn, ...) -> czas_w_sekundach, wyniki_fn...
function M.measure(fn, ...)
  local t0 = core.monotonic()
  local r = table.pack(fn(...))
  return core.monotonic() - t0, table.unpack(r, 1, r.n)
end

local Stopwatch = {}
Stopwatch.__index = Stopwatch
Stopwatch.__tostring = function(sw)
  return M.duration(sw:elapsed())
end

function Stopwatch:elapsed()
  return core.monotonic() - self.t0
end

--- lap() -> czas od poprzedniego lap()/startu
function Stopwatch:lap()
  local now = core.monotonic()
  local d = now - self.last
  self.last = now
  return d
end

function Stopwatch:reset()
  self.t0 = core.monotonic()
  self.last = self.t0
  return self
end

function M.stopwatch()
  local t = core.monotonic()
  return setmetatable({ t0 = t, last = t }, Stopwatch)
end

return M
