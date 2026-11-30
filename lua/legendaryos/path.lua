local M = {}

function M.is_abs(p)
  return p:sub(1, 1) == "/"
end

function M.normalize(p)
  if p == "" then
    return "."
  end
  local abs = M.is_abs(p)
  local out = {}
  for seg in p:gmatch("[^/]+") do
    if seg == "." then
      -- pomiń
    elseif seg == ".." then
      if #out > 0 and out[#out] ~= ".." then
        out[#out] = nil
      elseif not abs then
        out[#out + 1] = ".."
      end
    else
      out[#out + 1] = seg
    end
  end
  local s = table.concat(out, "/")
  if abs then
    return "/" .. s
  end
  return s == "" and "." or s
end

--- join("a", "b", "/abs") -> "/abs"  (absolutny człon resetuje, jak w Pythonie)
function M.join(...)
  local res
  for i = 1, select("#", ...) do
    local p = select(i, ...)
    if p ~= nil and p ~= "" then
      if res == nil or p:sub(1, 1) == "/" then
        res = p
      elseif res:sub(-1) == "/" then
        res = res .. p
      else
        res = res .. "/" .. p
      end
    end
  end
  return res or ""
end

function M.dirname(p)
  if p == "" then
    return "."
  end
  local s = p:gsub("/+$", "")
  if s == "" then
    return "/"
  end
  local d = s:match("^(.*)/[^/]*$")
  if d == nil then
    return "."
  end
  d = d:gsub("/+$", "")
  return d == "" and "/" or d
end

function M.basename(p, suffix)
  local s = p:gsub("/+$", "")
  local b = s:match("[^/]*$")
  if suffix and suffix ~= "" and b ~= suffix and b:sub(-#suffix) == suffix then
    b = b:sub(1, #b - #suffix)
  end
  return b
end

--- Rozszerzenie z kropką: "a/b.tar.gz" -> ".gz"; ".bashrc" -> "".
function M.ext(p)
  return M.basename(p):match("^.+(%.[^.]+)$") or ""
end

function M.stem(p)
  local b = M.basename(p)
  local e = M.ext(b)
  return e ~= "" and b:sub(1, #b - #e) or b
end

function M.split(p)
  return M.dirname(p), M.basename(p)
end

function M.parts(p)
  local t = {}
  if M.is_abs(p) then
    t[1] = "/"
  end
  for seg in p:gmatch("[^/]+") do
    t[#t + 1] = seg
  end
  return t
end

--- Ścieżka bezwzględna (znormalizowana), względna liczona od cwd.
function M.abs(p)
  if M.is_abs(p) then
    return M.normalize(p)
  end
  local cwd = require("legendaryos.core").getcwd()
  return M.normalize(M.join(cwd, p))
end

--- relative("/a/b/c", "/a") -> "b/c"
function M.relative(p, start)
  local a, b = M.parts(M.abs(p)), M.parts(M.abs(start or "."))
  local i = 1
  while i <= #a and i <= #b and a[i] == b[i] do
    i = i + 1
  end
  local out = {}
  for _ = i, #b do
    out[#out + 1] = ".."
  end
  for j = i, #a do
    out[#out + 1] = a[j]
  end
  return #out == 0 and "." or table.concat(out, "/")
end

--- Rozwija "~" i "~/x" do $HOME.
function M.expanduser(p)
  if p == "~" or p:sub(1, 2) == "~/" then
    local home = os.getenv("HOME")
    if home then
      return home .. p:sub(2)
    end
  end
  return p
end

return M
