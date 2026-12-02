local errors = require("legendaryos.errors")
local json = require("legendaryos.json")

--- YAML (praktyczny podzbiór): mapy i listy blokowe, kolekcje flow ([a, b], {a: 1}), napisy w cudzysłowach,
-- bloki | i > (z chomping -/+), komentarze, wiele dokumentów (parse_all). Typy wg YAML 1.2 core:
-- null/~, true/false, liczby (dec, 0x, 0o, float, .inf, .nan); "yes"/"no" to napisy.
-- Brak: kotwic/aliasów (&, *), tagów (!!), kluczy złożonych (?), wieloliniowych napisów w cudzysłowach.
-- null jest zwracany jako yaml.null (== json.null), chyba że opts.null_as_nil = true.
local M = {}

M.null = json.null

local function trim(s)
  return (s:match("^%s*(.-)%s*$"))
end

local function fail(msg, line)
  errors.throw("yaml", line and ("linia " .. line .. ": " .. msg) or msg, { line = line })
end

local DQ = { n = "\n", t = "\t", r = "\r", ["0"] = "\0", ["\\"] = "\\", ['"'] = '"', ["/"] = "/", a = "\a", b = "\b", f = "\f", e = "\27", [" "] = " ", _ = "\194\160", N = "\194\133" }

-- czyta napis w cudzysłowach zaczynający się w s[i]; zwraca wartość i indeks za zamknięciem
local function read_quoted(s, i, line)
  local q = s:sub(i, i)
  local out = {}
  local p = i + 1
  while true do
    local c = s:sub(p, p)
    if c == "" then
      fail("niezamknięty napis w cudzysłowie", line)
    end
    if q == "'" then
      if c == "'" then
        if s:sub(p + 1, p + 1) == "'" then
          out[#out + 1] = "'"
          p = p + 2
        else
          return table.concat(out), p + 1
        end
      else
        out[#out + 1] = c
        p = p + 1
      end
    else
      if c == '"' then
        return table.concat(out), p + 1
      elseif c == "\\" then
        local n = s:sub(p + 1, p + 1)
        if DQ[n] then
          out[#out + 1] = DQ[n]
          p = p + 2
        elseif n == "x" or n == "u" or n == "U" then
          local d = n == "x" and 2 or (n == "u" and 4 or 8)
          local hex = s:sub(p + 2, p + 1 + d)
          if #hex ~= d or hex:find("%X") then
            fail("zła sekwencja \\" .. n, line)
          end
          out[#out + 1] = utf8.char(tonumber(hex, 16))
          p = p + 2 + d
        else
          fail("nieznana sekwencja ucieczki \\" .. n, line)
        end
      else
        out[#out + 1] = c
        p = p + 1
      end
    end
  end
end

local function plain(tok, opts)
  if tok == "" or tok == "~" or tok == "null" or tok == "Null" or tok == "NULL" then
    if opts.null_as_nil then return nil end
    return M.null
  end
  if tok == "true" or tok == "True" or tok == "TRUE" then return true end
  if tok == "false" or tok == "False" or tok == "FALSE" then return false end
  if tok:match("^[-+]?%d+$") then
    return math.tointeger(tonumber(tok)) or tonumber(tok)
  end
  if tok:match("^0x%x+$") then return tonumber(tok:sub(3), 16) end
  if tok:match("^0o[0-7]+$") then return tonumber(tok:sub(3), 8) end
  if tok:match("^[-+]?%d*%.%d+$") or tok:match("^[-+]?%d+%.%d*$") or tok:match("^[-+]?%d+%.?%d*[eE][-+]?%d+$")
      or tok:match("^[-+]?%.%d+[eE][-+]?%d+$") then
    return tonumber(tok) + 0.0
  end
  if tok == ".inf" or tok == ".Inf" or tok == "+.inf" then return math.huge end
  if tok == "-.inf" or tok == "-.Inf" then return -math.huge end
  if tok == ".nan" or tok == ".NaN" then return 0 / 0 end
  return tok
end

-- obcina komentarz (" #...") poza cudzysłowami
local function strip_comment(s)
  local i, n = 1, #s
  local q
  while i <= n do
    local c = s:sub(i, i)
    if q then
      if q == '"' and c == "\\" then
        i = i + 1
      elseif c == q then
        q = nil
      end
    elseif (c == '"' or c == "'") and (i == 1 or s:sub(i - 1, i - 1):match("[%s%[{,:%-]")) then
      q = c
    elseif c == "#" and (i == 1 or s:sub(i - 1, i - 1):match("%s")) then
      return (s:sub(1, i - 1):gsub("%s+$", ""))
    end
    i = i + 1
  end
  return (s:gsub("%s+$", ""))
end

-- klucz mapy w tekście: zwraca klucz, reszta (po dwukropku) albo nil
local function split_key(text)
  local c = text:sub(1, 1)
  if c == '"' or c == "'" then
    local ok, val, after = pcall(read_quoted, text, 1, nil)
    if not ok then return nil end
    local rest = text:sub(after):match("^%s*:(.*)$")
    if rest ~= nil and (rest == "" or rest:sub(1, 1):match("%s")) then
      return val, trim(rest)
    end
    return nil
  end
  if c == "[" or c == "{" or c == "|" or c == ">" or c == "&" or c == "*" or c == "!" then
    return nil
  end
  local from = 1
  while true do
    local p = text:find(":", from, true)
    if not p then return nil end
    local nxt = text:sub(p + 1, p + 1)
    if nxt == "" or nxt == " " or nxt == "\t" then
      local key = trim(text:sub(1, p - 1))
      if key == "" then return nil end
      return key, trim(text:sub(p + 1))
    end
    from = p + 1
  end
end

-- ---------------------------------------------------------------- kolekcje flow

local function flow_parse(s, opts, line)
  local pos = 1
  local function ws()
    pos = s:find("[^%s]", pos) or (#s + 1)
  end
  local value
  local function scalar(stop_colon)
    ws()
    local c = s:sub(pos, pos)
    if c == '"' or c == "'" then
      local v, nxt = read_quoted(s, pos, line)
      pos = nxt
      return v, true
    end
    local start = pos
    while pos <= #s do
      local ch = s:sub(pos, pos)
      if ch == "," or ch == "]" or ch == "}" then break end
      if ch == ":" then
        local nx = s:sub(pos + 1, pos + 1)
        if nx == "" or nx:match("[%s,%]}]") then
          if stop_colon then break end
        end
      end
      pos = pos + 1
    end
    return trim(s:sub(start, pos - 1)), false
  end
  value = function()
    ws()
    local c = s:sub(pos, pos)
    if c == "[" then
      pos = pos + 1
      local list = {}
      while true do
        ws()
        if s:sub(pos, pos) == "]" then pos = pos + 1 break end
        list[#list + 1] = value()
        ws()
        local d = s:sub(pos, pos)
        if d == "," then pos = pos + 1
        elseif d == "]" then pos = pos + 1 break
        else fail("oczekiwano ',' lub ']'", line) end
      end
      return list
    elseif c == "{" then
      pos = pos + 1
      local map = {}
      while true do
        ws()
        if s:sub(pos, pos) == "}" then pos = pos + 1 break end
        local k = scalar(true)
        ws()
        local v = M.null
        if s:sub(pos, pos) == ":" then
          pos = pos + 1
          ws()
          local d = s:sub(pos, pos)
          if d == "," or d == "}" then
            v = M.null
          else
            v = value()
          end
        end
        map[k] = v
        ws()
        local d = s:sub(pos, pos)
        if d == "," then pos = pos + 1
        elseif d == "}" then pos = pos + 1 break
        else fail("oczekiwano ',' lub '}'", line) end
      end
      return map
    end
    local v, quoted = scalar(false)
    if quoted then return v end
    return plain(v, opts)
  end
  local v = value()
  ws()
  if pos <= #s then
    fail("niespodziewany tekst po kolekcji flow: " .. s:sub(pos), line)
  end
  return v
end

local function balanced(s)
  local depth, q = 0, nil
  local i = 1
  while i <= #s do
    local c = s:sub(i, i)
    if q then
      if q == '"' and c == "\\" then i = i + 1 elseif c == q then q = nil end
    elseif c == '"' or c == "'" then
      q = c
    elseif c == "[" or c == "{" then
      depth = depth + 1
    elseif c == "]" or c == "}" then
      depth = depth - 1
    end
    i = i + 1
  end
  return depth <= 0
end

-- ---------------------------------------------------------------- parser blokowy

local function parse_document(raw_text, opts)
  local raw = {}
  for l in (raw_text .. "\n"):gmatch("(.-)\r?\n") do
    raw[#raw + 1] = l
  end
  local lines = {}
  for ri, l in ipairs(raw) do
    local ind = #l:match("^ *")
    if l:sub(ind + 1, ind + 1) == "\t" and l:match("^%s*%S") then
      fail("tabulator jako wcięcie jest niedozwolony", ri)
    end
    local t = strip_comment(l:sub(ind + 1))
    if t ~= "" and not (ind == 0 and (t == "---" or t == "...")) then
      lines[#lines + 1] = { indent = ind, text = t, ri = ri }
    end
  end
  if #lines == 0 then
    return opts.null_as_nil and nil or M.null
  end

  local parse_node

  local function block_scalar(i, parent)
    local ln = lines[i]
    local style, chomp = ln.text:sub(1, 1), "clip"
    local mods = ln.text:sub(2)
    if mods:find("-", 1, true) then chomp = "strip" elseif mods:find("+", 1, true) then chomp = "keep" end
    local body, k = {}, ln.ri + 1
    local block_indent
    while k <= #raw do
      local l = raw[k]
      if l:match("^%s*$") then
        body[#body + 1] = ""
      else
        local ind = #l:match("^ *")
        if ind <= parent then break end
        block_indent = block_indent or ind
        if ind < block_indent then break end
        body[#body + 1] = l:sub(block_indent + 1)
      end
      k = k + 1
    end
    -- końcowe puste linie
    local trailing = 0
    while #body > 0 and body[#body] == "" do
      body[#body] = nil
      trailing = trailing + 1
    end
    local text
    if style == "|" then
      text = table.concat(body, "\n")
    else
      text = ""
      for idx, l in ipairs(body) do
        if idx == 1 then
          text = l
        else
          local prev = body[idx - 1]
          if l == "" then
            text = text .. "\n"
          elseif prev == "" then
            text = text .. l
          elseif l:match("^%s") or prev:match("^%s") then
            text = text .. "\n" .. l
          else
            text = text .. " " .. l
          end
        end
      end
    end
    if #body > 0 then
      if chomp == "clip" then text = text .. "\n"
      elseif chomp == "keep" then text = text .. string.rep("\n", trailing + 1) end
    end
    local j = i + 1
    while lines[j] and lines[j].ri < k do
      j = j + 1
    end
    return text, j
  end

  local function parse_seq(i, indent)
    local list = {}
    while lines[i] and lines[i].indent == indent and (lines[i].text == "-" or lines[i].text:sub(1, 2) == "- ") do
      local ln = lines[i]
      local content = trim(ln.text:sub(2))
      if content == "" then
        if lines[i + 1] and lines[i + 1].indent > indent then
          local v
          v, i = parse_node(i + 1, indent)
          list[#list + 1] = v
        else
          list[#list + 1] = opts.null_as_nil and false or M.null
          i = i + 1
        end
      else
        local offset = #ln.text - #ln.text:sub(2):gsub("^%s*", "")
        lines[i] = { indent = indent + offset, text = content, ri = ln.ri }
        local v
        v, i = parse_node(i, indent)
        list[#list + 1] = v
      end
    end
    if lines[i] and lines[i].indent > indent then
      fail("błędne wcięcie", lines[i].ri)
    end
    return list, i
  end

  local function parse_map(i, indent)
    local map = {}
    while lines[i] and lines[i].indent == indent do
      local ln = lines[i]
      local key, rest = split_key(ln.text)
      if key == nil then
        fail("oczekiwano 'klucz: wartość'", ln.ri)
      end
      if map[key] ~= nil then
        fail("powtórzony klucz '" .. key .. "'", ln.ri)
      end
      local v
      if rest == "" then
        local nxt = lines[i + 1]
        if nxt and nxt.indent > indent then
          v, i = parse_node(i + 1, indent)
        elseif nxt and nxt.indent == indent and (nxt.text == "-" or nxt.text:sub(1, 2) == "- ") then
          v, i = parse_seq(i + 1, indent)
        else
          v = M.null
          i = i + 1
        end
      else
        lines[i] = { indent = indent + 1, text = rest, ri = ln.ri }
        v, i = parse_node(i, indent, true)
      end
      if v == nil then v = false end
      map[key] = v
    end
    if lines[i] and lines[i].indent > indent then
      fail("błędne wcięcie", lines[i].ri)
    end
    for k, v in pairs(map) do
      if v == false and opts.null_as_nil then map[k] = nil end
    end
    return map, i
  end

  parse_node = function(i, parent, inline)
    local ln = lines[i]
    local text = ln.text
    if not inline then
      if text == "-" or text:sub(1, 2) == "- " then
        return parse_seq(i, ln.indent)
      end
    end
    if text:match("^[|>][+-]?%d?[+-]?$") then
      return block_scalar(i, parent)
    end
    local c = text:sub(1, 1)
    if c == "&" or c == "*" or c == "!" then
      fail("kotwice, aliasy i tagi nie są obsługiwane", ln.ri)
    end
    if c == "[" or c == "{" then
      local buf, j = text, i
      while not balanced(buf) do
        j = j + 1
        if not lines[j] then
          fail("niezamknięta kolekcja flow", ln.ri)
        end
        buf = buf .. " " .. lines[j].text
      end
      return flow_parse(buf, opts, ln.ri), j + 1
    end
    if not inline and split_key(text) then
      return parse_map(i, ln.indent)
    end
    if c == '"' or c == "'" then
      local v, after = read_quoted(text, 1, ln.ri)
      if trim(text:sub(after)) ~= "" then
        fail("niespodziewany tekst po napisie w cudzysłowie", ln.ri)
      end
      return v, i + 1
    end
    -- zwykły skalar, ewentualnie wieloliniowy (składany spacjami)
    local parts, j = { text }, i + 1
    while lines[j] and lines[j].indent > parent do
      parts[#parts + 1] = lines[j].text
      j = j + 1
    end
    return plain(table.concat(parts, " "), opts), j
  end

  local v, i = parse_node(1, -1)
  if lines[i] then
    fail("niespodziewana treść", lines[i].ri)
  end
  return v
end

--- decode(tekst, {null_as_nil=false}) -> wartość (pierwszy dokument)
function M.decode(text, opts)
  return parse_document(text, opts or {})
end

--- decode_all(tekst) -> lista dokumentów rozdzielonych "---"
function M.decode_all(text, opts)
  local docs, cur = {}, {}
  for l in (text .. "\n"):gmatch("(.-)\r?\n") do
    if l:match("^%-%-%-%s*$") or l:match("^%-%-%-%s") then
      if #cur > 0 then
        docs[#docs + 1] = table.concat(cur, "\n")
      end
      cur = {}
    elseif l:match("^%.%.%.%s*$") then
      docs[#docs + 1] = table.concat(cur, "\n")
      cur = {}
    else
      cur[#cur + 1] = l
    end
  end
  if #cur > 0 and table.concat(cur):match("%S") then
    docs[#docs + 1] = table.concat(cur, "\n")
  end
  local out = {}
  for i, d in ipairs(docs) do
    out[i] = parse_document(d, opts or {})
  end
  return out
end

-- ---------------------------------------------------------------- encode

local ESC_Q = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\t"] = "\\t", ["\r"] = "\\r", ["\0"] = "\\0" }

local function dquote(s)
  return '"' .. s:gsub('[%c"\\]', function(c)
    return ESC_Q[c] or string.format("\\x%02x", c:byte())
  end) .. '"'
end

local function str_scalar(s)
  local needs = s == "" or s:match("^%s") or s:match("%s$") or s:find("[%c]")
      or s:find(": ", 1, true) or s:find(" #", 1, true) or s:sub(-1) == ":"
      or s:sub(1, 1):find("[%-%?:,%[%]{}#&*!|>'\"%%@`]") ~= nil
  if not needs and ({ yes = 1, no = 1, on = 1, off = 1, y = 1, n = 1 })[s:lower()] then
    needs = true -- YAML 1.1 czyta to jako boolean
  end
  if not needs then
    local v = plain(s, {})
    if type(v) ~= "string" then needs = true end
  end
  return needs and dquote(s) or s
end

local function float_str(x)
  if x ~= x then return ".nan" end
  if x == math.huge then return ".inf" end
  if x == -math.huge then return "-.inf" end
  local s = string.format("%.17g", x)
  if tonumber(string.format("%.15g", x)) == x then s = string.format("%.15g", x) end
  if not s:find("[%.eE]") then s = s .. ".0" end
  return s
end

local function is_seq(t)
  local mt = getmetatable(t)
  if mt and mt.__jsontype == "object" then return false end
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n == #t
end

local function scalar_str(v)
  local t = type(v)
  if v == M.null then return "null" end
  if t == "boolean" then return tostring(v) end
  if t == "number" then return math.type(v) == "integer" and tostring(v) or float_str(v) end
  if t == "string" then return str_scalar(v) end
  errors.throw("yaml", "nie da się zapisać wartości typu " .. t)
end

local function sorted_keys(t)
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  return keys
end

local emit

local function empty_coll(v)
  if next(v) ~= nil then return nil end
  return is_seq(v) and (getmetatable(v) and getmetatable(v).__jsontype == "object" and "{}" or "[]") or "{}"
end

-- zwraca listę linii dla wartości v zagnieżdżonej na wcięciu `indent`
emit = function(v, indent)
  local pad = string.rep(" ", indent)
  local out = {}
  if v ~= M.null and type(v) == "table" then
    if is_seq(v) and next(v) ~= nil then
      for _, item in ipairs(v) do
        if type(item) == "table" and item ~= M.null and next(item) ~= nil then
          local sub = emit(item, indent + 2)
          sub[1] = pad .. "- " .. sub[1]:sub(indent + 3)
          for _, l in ipairs(sub) do out[#out + 1] = l end
        elseif type(item) == "table" and item ~= M.null then
          out[#out + 1] = pad .. "- " .. empty_coll(item)
        else
          out[#out + 1] = pad .. "- " .. scalar_str(item)
        end
      end
    else
      for _, k in ipairs(sorted_keys(v)) do
        local val = v[k]
        local key = str_scalar(tostring(k))
        if type(val) == "string" and val:find("\n", 1, true) and not val:find("[\0-\8\11-\31]") then
          local chomp = val:sub(-1) ~= "\n" and "-" or (val:sub(-2) == "\n\n" and "+" or "")
          out[#out + 1] = pad .. key .. ": |" .. chomp
          local body = val:gsub("\n+$", "")
          for l in (body .. "\n"):gmatch("(.-)\n") do
            out[#out + 1] = (l == "" and "" or (pad .. "  " .. l))
          end
          if chomp == "+" then
            for _ = 1, #val:match("\n+$") - 1 do out[#out + 1] = "" end
          end
        elseif type(val) == "table" and val ~= M.null then
          local e = empty_coll(val)
          if e then
            out[#out + 1] = pad .. key .. ": " .. e
          else
            out[#out + 1] = pad .. key .. ":"
            for _, l in ipairs(emit(val, indent + 2)) do out[#out + 1] = l end
          end
        else
          out[#out + 1] = pad .. key .. ": " .. scalar_str(val)
        end
      end
    end
  else
    out[1] = pad .. scalar_str(v)
  end
  return out
end

--- encode(wartość) -> tekst YAML (klucze posortowane; pusta tabela to [] — użyj json.object({}) dla {})
function M.encode(v)
  if type(v) == "table" and v ~= M.null then
    local e = empty_coll(v)
    if e then return e .. "\n" end
  end
  return table.concat(emit(v, 0), "\n") .. "\n"
end

function M.load(path, opts)
  return M.decode(require("legendaryos.fs").read(path), opts)
end

function M.save(path, v)
  require("legendaryos.fs").write_atomic(path, M.encode(v))
  return path
end

return M
