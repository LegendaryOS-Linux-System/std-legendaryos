local M = {}

local Error = {}
Error.__index = Error
Error.__tostring = function(e)
  return e.message
end

--- Numery errno (Linux) potrzebne w kodzie skryptów.
M.errno = {
  EPERM = 1, ENOENT = 2, EACCES = 13, EEXIST = 17, EXDEV = 18, ENOTDIR = 20,
  EISDIR = 21, EINVAL = 22, ENOTEMPTY = 39,
}

function M.new(kind, message, fields)
  local e = setmetatable(fields or {}, Error)
  e.kind = kind
  e.message = message
  return e
end

--- Rzuca ustrukturyzowany błąd.
function M.throw(kind, message, fields)
  error(M.new(kind, message, fields), 0)
end

--- Czy `v` jest błędem biblioteki (opcjonalnie danego rodzaju)?
function M.is(v, kind)
  return getmetatable(v) == Error and (kind == nil or v.kind == kind)
end

--- try(fn, ...) -> wynik | nil, błąd. Zamiast pcall, gdy chcesz stylu `nil, err`.
function M.try(fn, ...)
  local r = table.pack(pcall(fn, ...))
  if r[1] then
    return table.unpack(r, 2, r.n)
  end
  return nil, r[2]
end

--- finally(fn, cleanup): uruchamia cleanup zawsze, błąd z fn ma pierwszeństwo.
function M.finally(fn, cleanup)
  local r = table.pack(pcall(fn))
  local ok2, err2 = pcall(cleanup)
  if not r[1] then
    error(r[2], 0)
  end
  if not ok2 then
    error(err2, 0)
  end
  return table.unpack(r, 2, r.n)
end

M.Error = Error
return M
