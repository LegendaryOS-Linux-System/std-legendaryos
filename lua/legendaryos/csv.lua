local errors = require("legendaryos.errors")

--- CSV / TSV zgodne z RFC 4180: cudzysłowy, "" jako cudzysłów, nowe linie w polach, BOM, \r\n.
local M = {}

local function class_escape(c)
  return (c:gsub("[%^%]%-%%]", "%%%0"))
end

local function convert(v)
  if v == "true" then return true end
  if v == "false" then return false end
  if v:match("^[+-]?%d+$") then return math.tointeger(tonumber(v)) or tonumber(v) end
  if v:match("^[+-]?%d*%.%d+$") or v:match("^[+-]?%d+%.%d*$") or v:match("^[+-]?%d+%.?%d*[eE][+-]?%d+$") then
    return tonumber(v)
  end
  return v
end

--- decode(tekst, opts) -> lista wierszy (tablic) albo rekordów (+ lista nazw kolumn)
-- opts: sep=",", quote='"', header=false (true: pierwszy wiersz = nazwy; albo lista nazw),
--       trim=false, types=false (liczby/boolean), skip_empty=true, comment=nil (prefiks linii komentarza)
function M.decode(text, opts)
  opts = opts or {}
  local sep = opts.sep or ","
  local q = opts.quote or '"'
  local sepclass = "[" .. class_escape(sep) .. "\r\n]"
  local n = #text
  local pos = 1
  if text:sub(1, 3) == "\239\187\191" then
    pos = 4
  end
  local rows, row = {}, {}
  local line_no = 1
  while pos <= n do
    if opts.comment and #row == 0 and text:sub(pos, pos + #opts.comment - 1) == opts.comment then
      pos = (text:find("\n", pos, true) or n) + 1
      line_no = line_no + 1
    else
      while true do
        local value
        local was_quoted = false
        if text:sub(pos, pos) == q then
          was_quoted = true
          local buf = {}
          pos = pos + 1
          while true do
            local j = text:find(q, pos, true)
            if not j then
              errors.throw("csv", ("linia %d: niezamknięty cudzysłów"):format(line_no), { line = line_no })
            end
            buf[#buf + 1] = text:sub(pos, j - 1)
            if text:sub(j + 1, j + 1) == q then
              buf[#buf + 1] = q
              pos = j + 2
            else
              pos = j + 1
              break
            end
          end
          value = table.concat(buf)
          local k = text:find(sepclass, pos) or (n + 1)
          if k > pos then
            value = value .. text:sub(pos, k - 1) -- tolerancja: śmieci po zamykającym cudzysłowie
            pos = k
          end
        else
          local k = text:find(sepclass, pos) or (n + 1)
          value = text:sub(pos, k - 1)
          if opts.trim then
            value = value:match("^%s*(.-)%s*$")
          end
          pos = k
        end
        if opts.types and not was_quoted then
          value = convert(value)
        end
        row[#row + 1] = value
        local c = text:sub(pos, pos)
        if c == sep then
          pos = pos + 1
        else
          if c == "\r" then
            pos = pos + 1
            if text:sub(pos, pos) == "\n" then pos = pos + 1 end
          elseif c == "\n" then
            pos = pos + 1
          end
          local blank = #row == 1 and row[1] == "" and not was_quoted
          if not (blank and opts.skip_empty ~= false) then
            rows[#rows + 1] = row
          end
          row = {}
          line_no = line_no + 1
          break
        end
      end
    end
  end
  if opts.header then
    local names
    if type(opts.header) == "table" then
      names = opts.header
    else
      names = table.remove(rows, 1) or {}
    end
    local recs = {}
    for i, r in ipairs(rows) do
      local rec = {}
      for j, name in ipairs(names) do
        rec[name] = r[j]
      end
      recs[i] = rec
    end
    return recs, names
  end
  return rows
end

local function field(v, sep, q)
  if v == nil then return "" end
  v = tostring(v)
  if v:find(sep, 1, true) or v:find(q, 1, true) or v:find("[\r\n]") or v:match("^%s") or v:match("%s$") then
    return q .. v:gsub(q, q .. q) .. q
  end
  return v
end

--- encode(wiersze, {sep=",", quote='"', header=true, columns=nil, newline="\n"}) -> tekst
-- Wiersze mogą być tablicami albo rekordami (kolumny = opts.columns albo posortowana suma kluczy).
function M.encode(rows, opts)
  opts = opts or {}
  local sep, q, nl = opts.sep or ",", opts.quote or '"', opts.newline or "\n"
  local out = {}
  local first = rows[1]
  local records = type(first) == "table" and first[1] == nil and next(first) ~= nil
  local cols = opts.columns
  if records and not cols then
    local seen = {}
    cols = {}
    for _, r in ipairs(rows) do
      for k in pairs(r) do
        if not seen[k] then
          seen[k] = true
          cols[#cols + 1] = k
        end
      end
    end
    table.sort(cols, function(a, b) return tostring(a) < tostring(b) end)
  end
  if records and opts.header ~= false then
    local h = {}
    for i, c in ipairs(cols) do h[i] = field(c, sep, q) end
    out[#out + 1] = table.concat(h, sep)
  end
  for _, r in ipairs(rows) do
    local line = {}
    if records then
      for i, c in ipairs(cols) do line[i] = field(r[c], sep, q) end
    else
      for i = 1, #r do line[i] = field(r[i], sep, q) end
    end
    out[#out + 1] = table.concat(line, sep)
  end
  return table.concat(out, nl) .. (#out > 0 and nl or "")
end

function M.load(path, opts)
  return M.decode(require("legendaryos.fs").read(path), opts)
end

function M.save(path, rows, opts)
  require("legendaryos.fs").write_atomic(path, M.encode(rows, opts))
  return path
end

return M
