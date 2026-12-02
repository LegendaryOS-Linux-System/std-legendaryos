local errors = require("legendaryos.errors")

--- TOML 1.0: tabele, tablice tabel, dotted keys, wszystkie typy napisów, liczby, tablice, tabele inline.
-- Daty i godziny TOML są zwracane jako napisy (bez zamiany na czas).
local M = {}

local ArrayMT = { __tomltype = "array" }
local TableMT = { __tomltype = "table" }

--- array(t): oznacza tablicę jako tablicę TOML (ważne dla pustych: [] zamiast {}).
function M.array(t)
  return setmetatable(t or {}, ArrayMT)
end

--- table(t): oznacza tabelę jako tabelę TOML (ważne dla pustych).
function M.table(t)
  return setmetatable(t or {}, TableMT)
end

local ESC = { b = "\b", t = "\t", n = "\n", f = "\f", r = "\r", ['"'] = '"', ["\\"] = "\\" }

local function decode(src)
  local pos, len = 1, #src
  local aot, explicit = {}, {}
  local root = M.table({})
  local cur = root

  local function lineno()
    local n = 1
    for _ in src:sub(1, pos - 1):gmatch("\n") do
      n = n + 1
    end
    return n
  end
  local function err(msg)
    local l = lineno()
    errors.throw("toml", ("linia %d: %s"):format(l, msg), { line = l })
  end

  local function skip_ws()
    pos = src:find("[^ \t]", pos) or (len + 1)
  end
  local function skip_comment()
    if src:sub(pos, pos) == "#" then
      pos = src:find("\n", pos, true) or (len + 1)
    end
  end
  local function skip_all()
    while true do
      skip_ws()
      local c = src:sub(pos, pos)
      if c == "#" then
        skip_comment()
      elseif c == "\n" or c == "\r" then
        pos = pos + 1
      else
        break
      end
    end
  end
  local function end_of_line()
    skip_ws()
    skip_comment()
    local c = src:sub(pos, pos)
    if c == "\r" then
      pos = pos + 1
      c = src:sub(pos, pos)
    end
    if c == "\n" then
      pos = pos + 1
    elseif c ~= "" then
      err("oczekiwano końca linii, a jest '" .. c .. "'")
    end
  end
  local function expect(s)
    if src:sub(pos, pos + #s - 1) ~= s then
      err("oczekiwano '" .. s .. "'")
    end
    pos = pos + #s
  end

  -- pos stoi na otwierającym cudzysłowie
  local function read_string()
    local q = src:sub(pos, pos)
    local multi = src:sub(pos, pos + 2) == q:rep(3)
    pos = pos + (multi and 3 or 1)
    if multi then
      if src:sub(pos, pos) == "\r" then pos = pos + 1 end
      if src:sub(pos, pos) == "\n" then pos = pos + 1 end
    end
    local out = {}
    while true do
      local c = src:sub(pos, pos)
      if c == "" then
        err("niezamknięty napis")
      end
      if c == q then
        if not multi then
          pos = pos + 1
          return table.concat(out)
        end
        local run = src:match("^" .. q .. "+", pos)
        if #run >= 3 then
          out[#out + 1] = q:rep(#run - 3)
          pos = pos + #run
          return table.concat(out)
        end
        out[#out + 1] = run
        pos = pos + #run
      elseif c == "\n" and not multi then
        err("nowa linia w napisie jednoliniowym")
      elseif c == "\\" and q == '"' then
        local n = src:sub(pos + 1, pos + 1)
        if ESC[n] then
          out[#out + 1] = ESC[n]
          pos = pos + 2
        elseif n == "u" or n == "U" then
          local digits = n == "u" and 4 or 8
          local hex = src:sub(pos + 2, pos + 1 + digits)
          if #hex ~= digits or hex:find("%X") then
            err("zły znak \\" .. n)
          end
          out[#out + 1] = utf8.char(tonumber(hex, 16))
          pos = pos + 2 + digits
        elseif multi and n:match("[ \t\r\n]") then
          local _, e = src:find("^[ \t]*\r?\n[ \t\r\n]*", pos + 1)
          if not e then
            err("zła sekwencja \\")
          end
          pos = e + 1
        else
          err("nieznana sekwencja ucieczki \\" .. n)
        end
      else
        out[#out + 1] = c
        pos = pos + 1
      end
    end
  end

  local function parse_key()
    local parts = {}
    while true do
      skip_ws()
      local c = src:sub(pos, pos)
      if c == '"' or c == "'" then
        parts[#parts + 1] = read_string()
      else
        local bare = src:match("^[%w_%-]+", pos)
        if not bare then
          err("oczekiwano klucza")
        end
        parts[#parts + 1] = bare
        pos = pos + #bare
      end
      skip_ws()
      if src:sub(pos, pos) == "." then
        pos = pos + 1
      else
        return parts
      end
    end
  end

  local function convert(tok)
    if tok == "true" then return true end
    if tok == "false" then return false end
    if tok == "inf" or tok == "+inf" then return math.huge end
    if tok == "-inf" then return -math.huge end
    if tok == "nan" or tok == "+nan" or tok == "-nan" then return 0 / 0 end
    if tok:match("^%d%d%d%d%-%d%d%-%d%d") or tok:match("^%d%d:%d%d:%d%d") then
      return tok -- data/godzina jako napis
    end
    local clean = tok:gsub("_", "")
    if tok:match("^[+-]?%d[%d_]*$") then
      return math.tointeger(tonumber(clean)) or tonumber(clean)
    end
    if tok:match("^0x[%x_]+$") then return tonumber(clean:sub(3), 16) end
    if tok:match("^0o[0-7_]+$") then return tonumber(clean:sub(3), 8) end
    if tok:match("^0b[01_]+$") then return tonumber(clean:sub(3), 2) end
    if clean:match("^[+-]?%d+%.%d+$") or clean:match("^[+-]?%d+%.%d+[eE][+-]?%d+$") or clean:match("^[+-]?%d+[eE][+-]?%d+$") then
      return tonumber(clean) + 0.0
    end
    err("nieznana wartość: " .. tok)
  end

  local parse_value

  local function parse_array()
    pos = pos + 1
    local arr = M.array({})
    while true do
      skip_all()
      if src:sub(pos, pos) == "]" then
        pos = pos + 1
        return arr
      end
      arr[#arr + 1] = parse_value()
      skip_all()
      local c = src:sub(pos, pos)
      if c == "," then
        pos = pos + 1
      elseif c == "]" then
        pos = pos + 1
        return arr
      else
        err("oczekiwano ',' lub ']' w tablicy")
      end
    end
  end

  local function walk_dotted(t, keys)
    for i = 1, #keys - 1 do
      local k = keys[i]
      local v = t[k]
      if v == nil then
        v = M.table({})
        t[k] = v
      elseif type(v) ~= "table" or getmetatable(v) == ArrayMT then
        err("klucz '" .. k .. "' nie jest tabelą")
      end
      t = v
    end
    return t, keys[#keys]
  end

  local function parse_inline_table()
    pos = pos + 1
    local t = M.table({})
    skip_ws()
    if src:sub(pos, pos) == "}" then
      pos = pos + 1
      return t
    end
    while true do
      local keys = parse_key()
      skip_ws()
      expect("=")
      skip_ws()
      local v = parse_value()
      local target, last = walk_dotted(t, keys)
      if target[last] ~= nil then
        err("powtórzony klucz '" .. last .. "'")
      end
      target[last] = v
      skip_ws()
      local c = src:sub(pos, pos)
      if c == "," then
        pos = pos + 1
        skip_ws()
      elseif c == "}" then
        pos = pos + 1
        return t
      else
        err("oczekiwano ',' lub '}' w tabeli inline")
      end
    end
  end

  parse_value = function()
    local c = src:sub(pos, pos)
    if c == '"' or c == "'" then
      return read_string()
    elseif c == "[" then
      return parse_array()
    elseif c == "{" then
      return parse_inline_table()
    end
    local tok = src:match("^[^%s,%]}#]+", pos)
    if not tok then
      err("oczekiwano wartości")
    end
    pos = pos + #tok
    -- data i godzina oddzielone spacją
    if tok:match("^%d%d%d%d%-%d%d%-%d%d$") then
      local t2 = src:match("^ (%d%d:%d%d:%d%d[%.%d]*[Zz+%-%d:]*)", pos)
      if t2 then
        pos = pos + 1 + #t2
        tok = tok .. " " .. t2
      end
    end
    return convert(tok)
  end

  local function open_table(keys)
    local t = root
    for i = 1, #keys do
      local k = keys[i]
      local v = t[k]
      if v == nil then
        v = M.table({})
        t[k] = v
      elseif aot[v] then
        v = v[#v]
      elseif type(v) ~= "table" or getmetatable(v) == ArrayMT then
        err("klucz '" .. k .. "' nie jest tabelą")
      end
      t = v
    end
    return t
  end

  while true do
    skip_all()
    if pos > len then
      break
    end
    if src:sub(pos, pos) == "[" then
      if src:sub(pos, pos + 1) == "[[" then
        pos = pos + 2
        local keys = parse_key()
        skip_ws()
        expect("]]")
        local parent = open_table({ table.unpack(keys, 1, #keys - 1) })
        local last = keys[#keys]
        local arr = parent[last]
        if arr == nil then
          arr = M.array({})
          aot[arr] = true
          parent[last] = arr
        elseif not aot[arr] then
          err("'" .. last .. "' nie jest tablicą tabel")
        end
        local t = M.table({})
        explicit[t] = true
        arr[#arr + 1] = t
        cur = t
      else
        pos = pos + 1
        local keys = parse_key()
        skip_ws()
        expect("]")
        local t = open_table(keys)
        if explicit[t] then
          err("tabela [" .. table.concat(keys, ".") .. "] zdefiniowana ponownie")
        end
        explicit[t] = true
        cur = t
      end
      end_of_line()
    else
      local keys = parse_key()
      skip_ws()
      expect("=")
      skip_ws()
      local v = parse_value()
      local target, last = walk_dotted(cur, keys)
      if target[last] ~= nil then
        err("powtórzony klucz '" .. last .. "'")
      end
      target[last] = v
      end_of_line()
    end
  end
  return root
end

--- decode(tekst) -> tabela Lua (błąd "toml" z numerem linii)
function M.decode(text)
  return decode(text)
end

-- ---------------------------------------------------------------- encode

local QMAP = { ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\t"] = "\\t", ["\n"] = "\\n", ["\f"] = "\\f", ["\r"] = "\\r" }

local function quote(s)
  local esc = s:gsub('[%c"\\]', function(c)
    return QMAP[c] or string.format("\\u%04X", c:byte())
  end)
  return '"' .. esc .. '"'
end

local function fmt_key(k)
  if type(k) ~= "string" then
    errors.throw("toml", "klucze TOML muszą być napisami, a jest: " .. type(k))
  end
  return k:match("^[%w_%-]+$") and k or quote(k)
end

local function is_array(v)
  local mt = getmetatable(v)
  if mt and mt.__tomltype == "array" then return true end
  if mt and mt.__tomltype == "table" then return false end
  local n = 0
  for _ in pairs(v) do n = n + 1 end
  if n == 0 then return false end
  return n == #v
end

local function sorted_keys(t)
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  return keys
end

local function fmt_float(x)
  if x ~= x then return "nan" end
  if x == math.huge then return "inf" end
  if x == -math.huge then return "-inf" end
  local s = string.format("%.17g", x)
  if tonumber(string.format("%.15g", x)) == x then s = string.format("%.15g", x) end
  if not s:find("[%.eEn]") then s = s .. ".0" end
  return s
end

local function fmt_value(v)
  local t = type(v)
  if t == "string" then
    return quote(v)
  elseif t == "boolean" then
    return tostring(v)
  elseif t == "number" then
    return math.type(v) == "integer" and tostring(v) or fmt_float(v)
  elseif t == "table" then
    if is_array(v) then
      local items = {}
      for i, x in ipairs(v) do items[i] = fmt_value(x) end
      return "[" .. table.concat(items, ", ") .. "]"
    end
    local items = {}
    for _, k in ipairs(sorted_keys(v)) do
      items[#items + 1] = fmt_key(k) .. " = " .. fmt_value(v[k])
    end
    return "{" .. table.concat(items, ", ") .. "}"
  end
  errors.throw("toml", "nie da się zapisać wartości typu " .. t)
end

local function array_of_tables(v)
  if type(v) ~= "table" or not is_array(v) or #v == 0 then return false end
  for _, x in ipairs(v) do
    if type(x) ~= "table" or is_array(x) then return false end
  end
  return true
end

--- encode(tabela) -> tekst TOML (klucze posortowane; puste tabele/tablice oznacz toml.table()/toml.array())
function M.encode(t)
  local out = {}
  local function emit(tbl, prefix)
    local scalars, subs, aots = {}, {}, {}
    for _, k in ipairs(sorted_keys(tbl)) do
      local v = tbl[k]
      if type(v) == "table" and array_of_tables(v) then
        aots[#aots + 1] = k
      elseif type(v) == "table" and not is_array(v) then
        subs[#subs + 1] = k
      else
        scalars[#scalars + 1] = k
      end
    end
    for _, k in ipairs(scalars) do
      out[#out + 1] = fmt_key(k) .. " = " .. fmt_value(tbl[k])
    end
    local function path(k)
      return prefix and (prefix .. "." .. fmt_key(k)) or fmt_key(k)
    end
    for _, k in ipairs(subs) do
      local v = tbl[k]
      local has_scalar = next(v) == nil
      for _, vv in pairs(v) do
        if not (type(vv) == "table" and (array_of_tables(vv) or not is_array(vv))) then has_scalar = true end
      end
      if has_scalar then
        if #out > 0 then out[#out + 1] = "" end
        out[#out + 1] = "[" .. path(k) .. "]"
      end
      emit(v, path(k))
    end
    for _, k in ipairs(aots) do
      for _, item in ipairs(tbl[k]) do
        if #out > 0 then out[#out + 1] = "" end
        out[#out + 1] = "[[" .. path(k) .. "]]"
        emit(item, path(k))
      end
    end
  end
  emit(t, nil)
  return table.concat(out, "\n") .. "\n"
end

function M.load(path)
  return M.decode(require("legendaryos.fs").read(path))
end

function M.save(path, t)
  require("legendaryos.fs").write_atomic(path, M.encode(t))
  return path
end

return M
