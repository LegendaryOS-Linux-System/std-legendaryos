local core = require("legendaryos.core")
local errors = require("legendaryos.errors")

--- Wyrażenia regularne (silnik Rust `regex`; składnia jak w `grep -E`/PCRE bez lookaround i backreferencji).
-- Flagi: i (ignoruj wielkość), m (^ i $ per linia), s (kropka łapie \n), x (rozszerzony), U (zamień zachłanność), u (bez Unicode)
local M = {}

local Regex = {}
Regex.__index = Regex
Regex.__tostring = function(r)
  return "/" .. r.pattern .. "/" .. r.flags
end

local cache, ncache = {}, 0

--- compile(wzorzec, flagi) -> Regex (z pamięcią podręczną)
function M.compile(pat, flags)
  if getmetatable(pat) == Regex then
    return pat
  end
  flags = flags or ""
  local key = flags .. "\0" .. pat
  local c = cache[key]
  if c then
    return c
  end
  local h, msg = core.regex_new(pat, flags)
  if not h then
    errors.throw("regex", "niepoprawne wyrażenie regularne /" .. pat .. "/: " .. tostring(msg), { pattern = pat })
  end
  c = setmetatable({ h = h, pattern = pat, flags = flags, n = h:groups().count }, Regex)
  if ncache >= 256 then
    cache, ncache = {}, 0
  end
  cache[key] = c
  ncache = ncache + 1
  return c
end

function Regex:test(s, init)
  return self.h:is_match(s, init)
end

--- find(s, init) -> początek, koniec, grupy... (jak string.find; false = grupa nie wzięła udziału)
function Regex:find(s, init)
  local m = self.h:exec(s, init)
  if not m then
    return nil
  end
  return m.start, m.finish, table.unpack(m, 1, self.n)
end

--- match(s, init) -> {[0]=całość, [1]=grupa1, ..., named={}, start=, finish=} | nil
function Regex:match(s, init)
  return self.h:exec(s, init)
end

--- captures(s, init) -> grupy (albo całe dopasowanie, gdy brak grup) — jak string.match
function Regex:captures(s, init)
  local m = self.h:exec(s, init)
  if not m then
    return nil
  end
  if self.n == 0 then
    return m[0]
  end
  return table.unpack(m, 1, self.n)
end

function Regex:find_all(s, limit)
  return self.h:find_all(s, limit)
end

--- gmatch(s) -> iterator grup (jak string.gmatch)
function Regex:gmatch(s)
  local list, i = self.h:find_all(s), 0
  return function()
    i = i + 1
    local m = list[i]
    if not m then
      return nil
    end
    if self.n == 0 then
      return m[0]
    end
    return table.unpack(m, 1, self.n)
  end
end

--- iter(s) -> iterator tabel dopasowań (z named, start, finish)
function Regex:iter(s)
  local list, i = self.h:find_all(s), 0
  return function()
    i = i + 1
    return list[i]
  end
end

function Regex:split(s, limit)
  return self.h:split(s, limit)
end

--- gsub(s, repl, limit, {literal=false}) -> nowy napis, liczba zamian
-- repl: napis ($1, ${nazwa}, $$), funkcja(match) -> napis|nil|false (nil/false zostawia oryginał), albo tablica (klucz = grupa 1 lub całość)
function Regex:gsub(s, repl, limit, opts)
  local tr = type(repl)
  if tr == "string" then
    return self.h:replace(s, repl, limit or 0, opts and opts.literal or false)
  elseif tr ~= "function" and tr ~= "table" then
    errors.throw("regex", "gsub: zamiennik musi być napisem, funkcją lub tablicą")
  end
  local out, pos = {}, 1
  local list = self.h:find_all(s, limit)
  for _, m in ipairs(list) do
    out[#out + 1] = s:sub(pos, m.start - 1)
    local r
    if tr == "function" then
      r = repl(m)
    else
      r = repl[self.n > 0 and m[1] or m[0]]
    end
    out[#out + 1] = (r == nil or r == false) and m[0] or tostring(r)
    pos = m.finish + 1
  end
  out[#out + 1] = s:sub(pos)
  return table.concat(out), #list
end

-- ---------------------------------------------------------------- funkcje modułu (kolejność jak w string.*)

function M.test(s, pat, flags)
  return M.compile(pat, flags):test(s)
end
function M.find(s, pat, init, flags)
  return M.compile(pat, flags):find(s, init)
end
function M.match(s, pat, init, flags)
  return M.compile(pat, flags):match(s, init)
end
function M.captures(s, pat, init, flags)
  return M.compile(pat, flags):captures(s, init)
end
function M.find_all(s, pat, limit, flags)
  return M.compile(pat, flags):find_all(s, limit)
end
function M.gmatch(s, pat, flags)
  return M.compile(pat, flags):gmatch(s)
end
function M.gsub(s, pat, repl, limit, flags)
  return M.compile(pat, flags):gsub(s, repl, limit)
end
function M.split(s, pat, limit, flags)
  return M.compile(pat, flags):split(s, limit)
end

--- escape(s): zamienia znaki specjalne na dosłowne
function M.escape(s)
  return (s:gsub("[%^%$%.%[%]%|%(%)%*%+%?%{%}\\%-#&~]", "\\%0"))
end

M.Regex = Regex
return M
