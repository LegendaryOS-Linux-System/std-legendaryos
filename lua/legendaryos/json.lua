local errors = require("legendaryos.errors")
local M = {}

M.null = setmetatable({}, { __tostring = function() return "null" end })

--- Oznacz pustą tabelę jako obiekt ({}) zamiast tablicy ([]).
function M.object(t)
  return setmetatable(t or {}, { __jsontype = "object" })
end

local escapes = { ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function quote(s)
  return '"' .. s:gsub('[%c"\\]', function(c)
    return escapes[c] or string.format("\\u%04x", c:byte())
  end) .. '"'
end

local function is_array(t)
  local mt = getmetatable(t)
  if mt and mt.__jsontype == "object" then
    return false
  end
  local n = 0
  for _ in pairs(t) do
    n = n + 1
  end
  if n == 0 then
    return true
  end
  return #t == n
end

local function encode(v, indent, level, seen)
  local tv = type(v)
  if v == nil or v == M.null then
    return "null"
  elseif tv == "boolean" then
    return tostring(v)
  elseif tv == "number" then
    if v ~= v or v == math.huge or v == -math.huge then
      errors.throw("json", "json.encode: NaN/Inf nie są dozwolone")
    end
    if math.type(v) == "integer" then
      return tostring(v)
    end
    return (string.format("%.14g", v))
  elseif tv == "string" then
    return quote(v)
  elseif tv == "table" then
    if seen[v] then
      errors.throw("json", "json.encode: cykliczna referencja")
    end
    seen[v] = true
    local parts = {}
    local nl, pad, padin, sep = "", "", "", ","
    if indent then
      nl = "\n"
      pad = string.rep(" ", indent * level)
      padin = string.rep(" ", indent * (level + 1))
    end
    local res
    if is_array(v) then
      for i = 1, #v do
        parts[i] = padin .. encode(v[i], indent, level + 1, seen)
      end
      res = #parts == 0 and "[]" or ("[" .. nl .. table.concat(parts, sep .. nl) .. nl .. pad .. "]")
    else
      local keys = {}
      for k in pairs(v) do
        if type(k) ~= "string" then
          errors.throw("json", "json.encode: klucze obiektu muszą być napisami")
        end
        keys[#keys + 1] = k
      end
      table.sort(keys)
      for i, k in ipairs(keys) do
        parts[i] = padin .. quote(k) .. (indent and ": " or ":") .. encode(v[k], indent, level + 1, seen)
      end
      res = #parts == 0 and "{}" or ("{" .. nl .. table.concat(parts, sep .. nl) .. nl .. pad .. "}")
    end
    seen[v] = nil
    return res
  end
  errors.throw("json", "json.encode: nieobsługiwany typ " .. tv)
end

--- encode(wartość, {indent = 2})
function M.encode(v, opts)
  return encode(v, opts and opts.indent, 0, {})
end

local function fail(s, i, msg)
  local line, col = 1, 1
  for k = 1, i - 1 do
    if s:byte(k) == 10 then
      line, col = line + 1, 1
    else
      col = col + 1
    end
  end
  errors.throw("json", string.format("json.decode: %s (linia %d, kolumna %d)", msg, line, col))
end

local function skip(s, i)
  return s:find("[^ \t\r\n]", i) or #s + 1
end

local decode_value

local function decode_string(s, i)
  local out, j = {}, i + 1
  while true do
    local a = s:find('[%c"\\]', j)
    if not a then
      fail(s, i, "niezamknięty napis")
    end
    out[#out + 1] = s:sub(j, a - 1)
    local c = s:sub(a, a)
    if c == '"' then
      return table.concat(out), a + 1
    elseif c == "\\" then
      local e = s:sub(a + 1, a + 1)
      local map = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
      if map[e] then
        out[#out + 1] = map[e]
        j = a + 2
      elseif e == "u" then
        local hex = s:match("^%x%x%x%x", a + 2)
        if not hex then
          fail(s, a, "niepoprawna sekwencja \\u")
        end
        local cp = tonumber(hex, 16)
        j = a + 6
        if cp >= 0xD800 and cp <= 0xDBFF then
          local lo = s:match("^\\u(%x%x%x%x)", j)
          lo = lo and tonumber(lo, 16)
          if lo and lo >= 0xDC00 and lo <= 0xDFFF then
            cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
            j = j + 6
          end
        end
        out[#out + 1] = utf8.char(cp)
      else
        fail(s, a, "niepoprawna sekwencja ucieczki")
      end
    else
      fail(s, a, "znak sterujący w napisie")
    end
  end
end

decode_value = function(s, i)
  i = skip(s, i)
  local c = s:sub(i, i)
  if c == "{" then
    local obj = {}
    i = skip(s, i + 1)
    if s:sub(i, i) == "}" then
      return M.object(obj), i + 1
    end
    while true do
      if s:sub(i, i) ~= '"' then
        fail(s, i, "oczekiwano klucza")
      end
      local k
      k, i = decode_string(s, i)
      i = skip(s, i)
      if s:sub(i, i) ~= ":" then
        fail(s, i, "oczekiwano ':'")
      end
      obj[k], i = decode_value(s, i + 1)
      i = skip(s, i)
      local d = s:sub(i, i)
      if d == "}" then
        return M.object(obj), i + 1
      elseif d ~= "," then
        fail(s, i, "oczekiwano ',' lub '}'")
      end
      i = skip(s, i + 1)
    end
  elseif c == "[" then
    local arr, n = {}, 0
    i = skip(s, i + 1)
    if s:sub(i, i) == "]" then
      return arr, i + 1
    end
    while true do
      n = n + 1
      arr[n], i = decode_value(s, i)
      i = skip(s, i)
      local d = s:sub(i, i)
      if d == "]" then
        return arr, i + 1
      elseif d ~= "," then
        fail(s, i, "oczekiwano ',' lub ']'")
      end
      i = i + 1
    end
  elseif c == '"' then
    return decode_string(s, i)
  elseif s:sub(i, i + 3) == "true" then
    return true, i + 4
  elseif s:sub(i, i + 4) == "false" then
    return false, i + 5
  elseif s:sub(i, i + 3) == "null" then
    return M.null, i + 4
  else
    local num = s:match("^-?%d+%.?%d*[eE]?[+-]?%d*", i)
    local v = num and tonumber(num)
    if not v then
      fail(s, i, "nieoczekiwany znak")
    end
    return v, i + #num
  end
end

function M.decode(s)
  local v, i = decode_value(s, 1)
  i = skip(s, i)
  if i <= #s then
    fail(s, i, "śmieci po wartości")
  end
  -- obiekty mają znacznik __jsontype, dzięki czemu puste {} wracają jako {} przy encode
  return v
end

return M
