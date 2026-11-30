local core = require("legendaryos.core")
local path = require("legendaryos.path")
local errors = require("legendaryos.errors")
local text = require("legendaryos.text")
local EN = errors.errno

local M = {}

local function must(op, p, v, msg, errno)
  if v == nil then
    errors.throw("fs", string.format("%s %s: %s", op, p, msg or "błąd"), { op = op, path = p, errno = errno })
  end
  return v
end

-- ---------------------------------------------------------------- metadane

--- stat(p, {follow=true}) -> tabela {type,size,mode,mtime,atime,ctime,uid,gid,nlink,ino,dev}
function M.stat(p, opts)
  local follow = not (opts and opts.follow == false)
  return must("stat", p, core.stat(p, follow))
end

function M.lstat(p)
  return M.stat(p, { follow = false })
end

--- Jak stat, ale zwraca nil gdy ścieżka nie istnieje.
function M.try_stat(p, opts)
  local follow = not (opts and opts.follow == false)
  local st = core.stat(p, follow)
  return st
end

function M.exists(p)
  return core.stat(p, true) ~= nil
end
function M.is_file(p)
  local s = core.stat(p, true)
  return s ~= nil and s.type == "file"
end
function M.is_dir(p)
  local s = core.stat(p, true)
  return s ~= nil and s.type == "dir"
end
function M.is_link(p)
  local s = core.stat(p, false)
  return s ~= nil and s.type == "link"
end
function M.is_executable(p)
  return M.is_file(p) and core.access(p, "x")
end
function M.readable(p)
  return core.access(p, "r")
end
function M.writable(p)
  return core.access(p, "w")
end
function M.size(p)
  return M.stat(p).size
end
function M.mtime(p)
  return M.stat(p).mtime
end

-- ---------------------------------------------------------------- odczyt / zapis

function M.read(p)
  local f, msg, errno = io.open(p, "rb")
  must("read", p, f, msg and msg:gsub("^.-: ", ""), errno)
  local data, rmsg, rerr = f:read("a")
  f:close()
  must("read", p, data, rmsg, rerr)
  return data
end

local function write_with(mode, op, p, data)
  local f, msg, errno = io.open(p, mode)
  must(op, p, f, msg and msg:gsub("^.-: ", ""), errno)
  local ok, wmsg, werr = f:write(data)
  local cok = f:close()
  must(op, p, ok and cok or nil, wmsg, werr)
  return p
end

function M.write(p, data)
  return write_with("wb", "write", p, data)
end
function M.append(p, data)
  return write_with("ab", "append", p, data)
end

--- Zapis atomowy: do pliku tymczasowego obok, potem rename().
function M.write_atomic(p, data, mode)
  local dir = path.dirname(p)
  local tmp = must("mktemp", dir, core.mkstemp(dir, "." .. path.basename(p) .. "."))
  local ok, err = pcall(function()
    write_with("wb", "write", tmp, data)
    if mode then
      M.chmod(tmp, mode)
    else
      M.chmod(tmp, M.try_stat(p) and M.stat(p).mode or (0x1a4)) -- 0644
    end
    must("rename", p, core.rename(tmp, p))
  end)
  if not ok then
    core.unlink(tmp)
    error(err, 0)
  end
  return p
end

function M.read_lines(p)
  return text.to_lines(M.read(p))
end
function M.lines(p)
  return text.lines(M.read(p))
end
function M.write_lines(p, list)
  if #list == 0 then
    return M.write(p, "")
  end
  return M.write(p, table.concat(list, "\n") .. "\n")
end

-- ---------------------------------------------------------------- katalogi

--- entries(dir) -> lista {name, type, path}, posortowana po nazwie.
function M.entries(dir)
  local list = must("ls", dir, core.readdir(dir))
  table.sort(list, function(a, b)
    return a.name < b.name
  end)
  for _, e in ipairs(list) do
    e.path = path.join(dir, e.name)
  end
  return list
end

--- ls(dir, {all=false, full=false}) -> lista nazw (lub pełnych ścieżek)
function M.ls(dir, opts)
  opts = opts or {}
  dir = dir or "."
  local out = {}
  for _, e in ipairs(M.entries(dir)) do
    if opts.all or e.name:sub(1, 1) ~= "." then
      out[#out + 1] = opts.full and e.path or e.name
    end
  end
  return out
end

function M.mkdir(p, mode)
  local ok, msg, errno = core.mkdir(p, mode)
  must("mkdir", p, ok, msg, errno)
  return p
end

function M.mkdir_p(p, mode)
  p = path.normalize(p)
  if M.is_dir(p) then
    return p
  end
  local parent = path.dirname(p)
  if parent ~= p then
    M.mkdir_p(parent, mode)
  end
  local ok, msg, errno = core.mkdir(p, mode)
  if not ok and not (errno == EN.EEXIST and M.is_dir(p)) then
    must("mkdir", p, nil, msg, errno)
  end
  return p
end

function M.rmdir(p)
  must("rmdir", p, core.rmdir(p))
  return p
end

function M.rm(p)
  must("rm", p, core.unlink(p))
  return p
end

--- rm -f: nie rzuca, gdy pliku nie ma.
function M.rm_f(p)
  local ok, msg, errno = core.unlink(p)
  if not ok and errno ~= EN.ENOENT then
    must("rm", p, nil, msg, errno)
  end
  return p
end

--- rm -rf (nie podąża za symlinkami; odmawia usunięcia "/" i pustej ścieżki).
function M.rm_rf(p)
  if p == "" then
    errors.throw("fs", "rm_rf: pusta ścieżka", { op = "rm_rf", path = p })
  end
  local st = core.stat(p, false)
  if not st then
    return p
  end
  if st.type == "dir" then
    local real = core.realpath(p)
    if real == "/" then
      errors.throw("fs", "rm_rf: odmowa usunięcia /", { op = "rm_rf", path = p })
    end
    for _, e in ipairs(must("rm_rf", p, core.readdir(p))) do
      M.rm_rf(path.join(p, e.name))
    end
    must("rmdir", p, core.rmdir(p))
  else
    must("rm", p, core.unlink(p))
  end
  return p
end

-- ---------------------------------------------------------------- kopiowanie / przenoszenie

local function into_dir(src, dst)
  if M.is_dir(dst) then
    return path.join(dst, path.basename(src))
  end
  return dst
end

--- cp(src, dst): plik; jeśli dst jest katalogiem, kopiuje do dst/nazwa. Zachowuje uprawnienia.
function M.cp(src, dst)
  dst = into_dir(src, dst)
  must("cp", src, core.copy_file(src, dst))
  return dst
end

local function copy_tree(src, dst)
  local st = M.lstat(src)
  if st.type == "link" then
    M.rm_f(dst)
    must("symlink", dst, core.symlink(must("readlink", src, core.readlink(src)), dst))
  elseif st.type == "dir" then
    if not M.is_dir(dst) then
      must("mkdir", dst, core.mkdir(dst, 0x1c0)) -- 0700 na czas kopiowania
    end
    for _, e in ipairs(M.entries(src)) do
      copy_tree(e.path, path.join(dst, e.name))
    end
    must("chmod", dst, core.chmod(dst, st.mode))
  else
    must("cp", src, core.copy_file(src, dst))
  end
end

--- cp -r: kopiuje drzewo (symlinki jako symlinki). Jeśli dst istnieje jako katalog -> dst/nazwa.
function M.cp_r(src, dst)
  dst = into_dir(src, dst)
  if M.is_dir(src) then
    local rs, rd = core.realpath(src), core.realpath(path.dirname(dst))
    if rs and rd and (rd == rs or rd:sub(1, #rs + 1) == rs .. "/") then
      errors.throw("fs", "cp_r: nie można skopiować katalogu do samego siebie: " .. src, { op = "cp_r", path = src })
    end
  end
  copy_tree(src, dst)
  return dst
end

--- mv: rename(), a przy EXDEV (inny system plików) kopiuje i usuwa.
function M.mv(src, dst)
  dst = into_dir(src, dst)
  local ok, msg, errno = core.rename(src, dst)
  if ok then
    return dst
  end
  if errno == EN.EXDEV then
    M.cp_r(src, dst)
    M.rm_rf(src)
    return dst
  end
  must("mv", src, nil, msg, errno)
end

-- ---------------------------------------------------------------- linki, uprawnienia, czas

function M.symlink(target, link)
  must("symlink", link, core.symlink(target, link))
  return link
end
function M.hardlink(target, link)
  must("hardlink", link, core.hardlink(target, link))
  return link
end
function M.readlink(p)
  return must("readlink", p, core.readlink(p))
end
function M.realpath(p)
  return must("realpath", p, core.realpath(p))
end

--- chmod(p, 0o755 | "755" | "+x" | "-w")
function M.chmod(p, mode)
  if type(mode) == "string" then
    local sign, bits = mode:match("^([+-])([rwx]+)$")
    if sign then
      local cur = M.stat(p).mode
      local m = 0
      for c in bits:gmatch(".") do
        m = m | ({ r = 0x124, w = 0x92, x = 0x49 })[c] -- 0444/0222/0111
      end
      mode = sign == "+" and (cur | m) or (cur & ~m)
    else
      mode = tonumber(mode, 8) or errors.throw("fs", "chmod: niepoprawny tryb '" .. mode .. "'", { op = "chmod", path = p })
    end
  end
  must("chmod", p, core.chmod(p, mode))
  return p
end

--- touch: tworzy pusty plik lub odświeża czas modyfikacji.
function M.touch(p)
  if M.try_stat(p) then
    must("touch", p, core.utime(p))
  else
    M.write(p, "")
  end
  return p
end

-- ---------------------------------------------------------------- cwd i pliki tymczasowe

function M.cwd()
  return must("getcwd", ".", core.getcwd())
end
function M.chdir(p)
  must("chdir", p, core.chdir(p))
  return p
end

local function tmp_root(opts)
  return (opts and opts.dir) or os.getenv("TMPDIR") or "/tmp"
end

function M.mktemp_dir(opts)
  return must("mktemp", tmp_root(opts), core.mkdtemp(tmp_root(opts), opts and opts.prefix))
end
function M.mktemp(opts)
  return must("mktemp", tmp_root(opts), core.mkstemp(tmp_root(opts), opts and opts.prefix))
end

--- with_tempdir(fn): fn(dir); katalog znika po wyjściu (także przy błędzie).
function M.with_tempdir(fn, opts)
  local dir = M.mktemp_dir(opts)
  return errors.finally(function()
    return fn(dir)
  end, function()
    M.rm_rf(dir)
  end)
end

-- ---------------------------------------------------------------- glob / fnmatch / walk

local function glob_to_lua(g)
  local out, i, n = { "^" }, 1, #g
  while i <= n do
    local c = g:sub(i, i)
    if c == "*" then
      out[#out + 1] = ".*"
    elseif c == "?" then
      out[#out + 1] = "."
    elseif c == "[" then
      local j = i + 1
      if g:sub(j, j) == "!" or g:sub(j, j) == "^" then
        j = j + 1
      end
      if g:sub(j, j) == "]" then
        j = j + 1
      end
      while j <= n and g:sub(j, j) ~= "]" do
        j = j + 1
      end
      if j > n then
        out[#out + 1] = "%["
      else
        local body = g:sub(i + 1, j - 1)
        local neg = body:sub(1, 1) == "!" or body:sub(1, 1) == "^"
        if neg then
          body = body:sub(2)
        end
        body = body:gsub("[%%%^%]]", "%%%0")
        out[#out + 1] = "[" .. (neg and "^" or "") .. body .. "]"
        i = j
      end
    elseif c:match("[%^%$%(%)%%%.%[%]%*%+%-%?]") then
      out[#out + 1] = "%" .. c
    else
      out[#out + 1] = c
    end
    i = i + 1
  end
  out[#out + 1] = "$"
  return table.concat(out)
end

--- fnmatch(nazwa, wzorzec): dopasowanie jednego członu ścieżki (* ? [abc] [!abc]).
function M.fnmatch(name, pattern)
  return name:find(glob_to_lua(pattern)) ~= nil
end

local function has_magic(s)
  return s:find("[%*%?%[]") ~= nil
end

-- {a,b} -> wiele wzorców (z zagnieżdżeniem)
local function expand_braces(p)
  local s = p:find("{", 1, true)
  if not s then
    return { p }
  end
  local depth, e, commas = 0, nil, {}
  for i = s, #p do
    local c = p:sub(i, i)
    if c == "{" then
      depth = depth + 1
    elseif c == "}" then
      depth = depth - 1
      if depth == 0 then
        e = i
        break
      end
    elseif c == "," and depth == 1 then
      commas[#commas + 1] = i
    end
  end
  if not e or #commas == 0 then
    return { p }
  end
  local pre, post = p:sub(1, s - 1), p:sub(e + 1)
  local out, from = {}, s + 1
  commas[#commas + 1] = e
  for _, cpos in ipairs(commas) do
    for _, alt in ipairs(expand_braces(p:sub(from, cpos - 1))) do
      for _, full in ipairs(expand_braces(pre .. alt .. post)) do
        out[#out + 1] = full
      end
    end
    from = cpos + 1
  end
  return out
end

local function glob_one(pattern, results, seen)
  local abs = path.is_abs(pattern)
  local segs = {}
  for s in pattern:gmatch("[^/]+") do
    segs[#segs + 1] = s
  end
  local function add(p)
    if not seen[p] then
      seen[p] = true
      results[#results + 1] = p
    end
  end
  local function join(base, name)
    if base == "" then
      return name
    end
    return path.join(base, name)
  end
  local function walk(base, idx)
    if idx > #segs then
      add(base == "" and "." or base)
      return
    end
    local seg = segs[idx]
    local dir = base == "" and "." or base
    if seg == "**" then
      walk(base, idx + 1)
      local list = core.readdir(dir)
      if list then
        table.sort(list, function(a, b) return a.name < b.name end)
        for _, e in ipairs(list) do
          if e.type == "dir" and e.name:sub(1, 1) ~= "." then
            walk(join(base, e.name), idx)
          end
        end
      end
    elseif not has_magic(seg) then
      local p = join(base, seg)
      if core.stat(p, false) then
        if idx == #segs or M.is_dir(p) then
          walk(p, idx + 1)
        end
      end
    else
      local list = core.readdir(dir)
      if not list then
        return
      end
      table.sort(list, function(a, b) return a.name < b.name end)
      local lp = glob_to_lua(seg)
      for _, e in ipairs(list) do
        if (e.name:sub(1, 1) ~= "." or seg:sub(1, 1) == ".") and e.name:find(lp) then
          local p = join(base, e.name)
          if idx == #segs or M.is_dir(p) then
            walk(p, idx + 1)
          end
        end
      end
    end
  end
  walk(abs and "/" or "", 1)
end

--- glob("src/**/*.lua", "*.{c,h}"...) -> posortowana lista ścieżek. `**` = dowolna głębokość.
function M.glob(...)
  local results, seen = {}, {}
  for i = 1, select("#", ...) do
    for _, pat in ipairs(expand_braces((select(i, ...)))) do
      glob_one(pat, results, seen)
    end
  end
  table.sort(results)
  return results
end

--- walk(root, {follow=false, topdown=true}) -> iterator (ścieżka, typ); root nie jest zwracany.
function M.walk(root, opts)
  opts = opts or {}
  local topdown = opts.topdown ~= false
  local visited = {}
  local function rec(dir)
    local list = core.readdir(dir)
    if not list then
      return
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    for _, e in ipairs(list) do
      local p = path.join(dir, e.name)
      local ty = e.type
      if ty == "link" and opts.follow then
        local st = core.stat(p, true)
        ty = st and st.type or "link"
      end
      local descend = ty == "dir"
      if descend and opts.follow then
        local real = core.realpath(p)
        if visited[real] then
          descend = false
        else
          visited[real] = true
        end
      end
      if topdown then
        coroutine.yield(p, ty)
      end
      if descend then
        rec(p)
      end
      if not topdown then
        coroutine.yield(p, ty)
      end
    end
  end
  return coroutine.wrap(function()
    if opts.follow then
      visited[core.realpath(root) or root] = true
    end
    rec(root)
  end)
end

return M
