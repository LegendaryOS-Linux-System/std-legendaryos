local errors = require("legendaryos.errors")

--- Pliki INI / .conf: [sekcje], klucz = wartość (albo klucz: wartość), komentarze ; i #.
local M = {}

local UNESC = { n = "\n", t = "\t", ["\\"] = "\\", ['"'] = '"', r = "\r" }

local function convert(v)
  if v == "true" then return true end
  if v == "false" then return false end
  if v:match("^[+-]?%d+$") then return math.tointeger(tonumber(v)) or tonumber(v) end
  if v:match("^[+-]?%d+%.%d+$") or v:match("^[+-]?%d+%.?%d*[eE][+-]?%d+$") then return tonumber(v) end
  return v
end

local function value_of(raw, opts, line_no)
  raw = raw:match("^%s*(.-)%s*$")
  local q = raw:sub(1, 1)
  if q == '"' then
    local body = raw:match('^"(.*)"%s*[;#]?.*$')
    if not body then
      errors.throw("ini", ("linia %d: niezamknięty cudzysłów"):format(line_no), { line = line_no })
    end
    return (body:gsub("\\(.)", function(c) return UNESC[c] or ("\\" .. c) end))
  elseif q == "'" then
    local body = raw:match("^'(.*)'%s*[;#]?.*$")
    if not body then
      errors.throw("ini", ("linia %d: niezamknięty cudzysłów"):format(line_no), { line = line_no })
    end
    return body
  end
  if opts.inline_comments ~= false then
    raw = raw:gsub("%s+[;#].*$", "")
  end
  if opts.types ~= false then
    return convert(raw)
  end
  return raw
end

--- decode(tekst, {types=true, inline_comments=true, nested=false, bare=false}) -> tabela
-- Klucze przed pierwszą sekcją trafiają do korzenia. nested=true: [a.b] tworzy tabele zagnieżdżone.
-- bare=true: linia bez '=' to klucz z wartością true (np. git config).
function M.decode(text, opts)
  opts = opts or {}
  local root = {}
  local cur = root
  local n = 0
  for line in (text .. "\n"):gmatch("(.-)\r?\n") do
    n = n + 1
    local l = line:match("^%s*(.-)%s*$")
    if l ~= "" and l:sub(1, 1) ~= ";" and l:sub(1, 1) ~= "#" then
      local sec = l:match("^%[(.-)%]$")
      if sec then
        sec = sec:match("^%s*(.-)%s*$")
        if opts.nested then
          cur = root
          for part in sec:gmatch("[^%.]+") do
            cur[part] = cur[part] or {}
            cur = cur[part]
          end
        else
          root[sec] = root[sec] or {}
          cur = root[sec]
        end
      else
        local k, v = l:match("^([^=:]-)%s*[=:]%s*(.*)$")
        if k and k ~= "" then
          cur[k:match("^%s*(.-)$")] = value_of(v, opts, n)
        elseif opts.bare then
          cur[l] = true
        else
          errors.throw("ini", ("linia %d: oczekiwano 'klucz = wartość': %s"):format(n, l), { line = n })
        end
      end
    end
  end
  return root
end

local function fmt_value(v)
  local t = type(v)
  if t == "boolean" or t == "number" then
    return tostring(v)
  end
  v = tostring(v)
  if v == "" or v:find("[;#\"'\n\r]") or v:match("^%s") or v:match("%s$") or v == "true" or v == "false" or tonumber(v) then
    local esc = v:gsub('[\\"\n\r\t]', { ["\\"] = "\\\\", ['"'] = '\\"', ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" })
    return '"' .. esc .. '"'
  end
  return v
end

local function sorted(t)
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  return keys
end

--- encode(tabela) -> tekst INI (skalary w korzeniu najpierw, potem sekcje; zagnieżdżone: [a.b])
function M.encode(t)
  local out = {}
  local function emit(tbl, name)
    local subs = {}
    local header_done = name == nil
    for _, k in ipairs(sorted(tbl)) do
      local v = tbl[k]
      if type(v) == "table" then
        subs[#subs + 1] = k
      else
        if not header_done then
          if #out > 0 then out[#out + 1] = "" end
          out[#out + 1] = "[" .. name .. "]"
          header_done = true
        end
        out[#out + 1] = tostring(k) .. " = " .. fmt_value(v)
      end
    end
    for _, k in ipairs(subs) do
      local full = name and (name .. "." .. k) or tostring(k)
      if next(tbl[k]) == nil then
        if #out > 0 then out[#out + 1] = "" end
        out[#out + 1] = "[" .. full .. "]"
      end
      emit(tbl[k], full)
    end
  end
  emit(t, nil)
  return table.concat(out, "\n") .. "\n"
end

function M.load(path, opts)
  return M.decode(require("legendaryos.fs").read(path), opts)
end

function M.save(path, t)
  require("legendaryos.fs").write_atomic(path, M.encode(t))
  return path
end

return M
