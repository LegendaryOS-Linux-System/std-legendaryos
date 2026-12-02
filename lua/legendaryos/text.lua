local M = {}

--- Iterator po liniach (\n i \r\n); bez pustej linii na końcu.
function M.lines(s)
  local pos, n = 1, #s
  return function()
    if pos > n then
      return nil
    end
    local e = s:find("\n", pos, true)
    local line
    if e then
      line = s:sub(pos, e - 1)
      pos = e + 1
    else
      line = s:sub(pos)
      pos = n + 1
    end
    if line:sub(-1) == "\r" then
      line = line:sub(1, -2)
    end
    return line
  end
end

function M.to_lines(s)
  local t = {}
  for l in M.lines(s) do
    t[#t + 1] = l
  end
  return t
end

function M.trim(s)
  return (s:match("^%s*(.-)%s*$"))
end
function M.ltrim(s)
  return (s:gsub("^%s+", ""))
end
function M.rtrim(s)
  return (s:gsub("%s+$", ""))
end

function M.startswith(s, p)
  return s:sub(1, #p) == p
end
function M.endswith(s, p)
  return p == "" or s:sub(-#p) == p
end

--- split(s, sep, max?) — sep jest tekstem dosłownym (nie wzorcem).
function M.split(s, sep, max)
  assert(sep ~= nil and sep ~= "", "text.split: separator nie może być pusty")
  local out, pos = {}, 1
  while true do
    if max and #out >= max - 1 then
      break
    end
    local a, b = s:find(sep, pos, true)
    if not a then
      break
    end
    out[#out + 1] = s:sub(pos, a - 1)
    pos = b + 1
  end
  out[#out + 1] = s:sub(pos)
  return out
end

--- fields("a  b\tc") -> {"a","b","c"}  (jak domyślny podział w awk)
function M.fields(s)
  local t = {}
  for w in s:gmatch("%S+") do
    t[#t + 1] = w
  end
  return t
end

function M.join(list, sep)
  return table.concat(list, sep or "")
end

--- Zamiana tekstu dosłownego (bez wzorców). Zwraca nowy napis i liczbę zamian.
function M.replace(s, from, to, max)
  local esc = from:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
  return s:gsub(esc, (to:gsub("%%", "%%%%")), max)
end

--- grep(tekst | lista, wzorzec, {plain=false, regex=false, flags="", invert=false}) -> lista linii
-- regex=true: wyrażenie regularne (jak `grep -E`), flags np. "i"; inaczej wzorzec Lua (albo dosłownie przy plain=true).
function M.grep(src, pat, opts)
  opts = opts or {}
  local list = type(src) == "string" and M.to_lines(src) or src
  local out = {}
  local rx = opts.regex and require("legendaryos.re").compile(pat, opts.flags) or nil
  for _, l in ipairs(list) do
    local hit
    if rx then
      hit = rx:test(l)
    else
      hit = l:find(pat, 1, opts.plain) ~= nil
    end
    if hit ~= (opts.invert == true) then
      out[#out + 1] = l
    end
  end
  return out
end

function M.indent(s, prefix)
  prefix = prefix or "  "
  local out = {}
  for l in M.lines(s) do
    out[#out + 1] = (l == "" and "" or prefix .. l)
  end
  return table.concat(out, "\n")
end

function M.dedent(s)
  local min
  for l in M.lines(s) do
    if l:match("%S") then
      local n = #l:match("^[ \t]*")
      if not min or n < min then
        min = n
      end
    end
  end
  min = min or 0
  local out = {}
  for l in M.lines(s) do
    out[#out + 1] = l:sub(min + 1)
  end
  return table.concat(out, "\n")
end

--- template("Cześć ${imie}", {imie="Ala"}); brak zmiennej = błąd, `${x:-domyślna}` ma wartość domyślną.
function M.template(s, vars)
  return (s:gsub("%${([%w_]+)(:?%-?[^}]*)}", function(name, rest)
    local v = vars[name]
    if v == nil then
      local def = rest:match("^:%-(.*)$")
      if def then
        return def
      end
      error("text.template: brak zmiennej '" .. name .. "'", 2)
    end
    return tostring(v)
  end))
end

--- table(wiersze) -> wyrównany tekst w kolumnach (jak `column -t`).
function M.table(rows, gap)
  gap = string.rep(" ", gap or 2)
  local widths = {}
  for _, r in ipairs(rows) do
    for i, c in ipairs(r) do
      local w = utf8.len(tostring(c)) or #tostring(c)
      if w > (widths[i] or 0) then
        widths[i] = w
      end
    end
  end
  local out = {}
  for _, r in ipairs(rows) do
    local cells = {}
    for i, c in ipairs(r) do
      c = tostring(c)
      local w = utf8.len(c) or #c
      cells[i] = (i < #r) and (c .. string.rep(" ", widths[i] - w)) or c
    end
    out[#out + 1] = table.concat(cells, gap)
  end
  return table.concat(out, "\n")
end

return M
