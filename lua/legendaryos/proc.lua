local core = require("legendaryos.core")
local errors = require("legendaryos.errors")
local text = require("legendaryos.text")
local json = require("legendaryos.json")

local M = {}

-- ---------------------------------------------------------------- argv

--- Dzieli napis na argv z cudzysłowami ('...', "...", \x), bez żadnych ekspansji ($, *, `).
function M.split(s)
  local out, cur, inword = {}, {}, false
  local i, n = 1, #s
  local function push()
    if inword then
      out[#out + 1] = table.concat(cur)
      cur, inword = {}, false
    end
  end
  while i <= n do
    local c = s:sub(i, i)
    if c:match("%s") then
      push()
    elseif c == "'" then
      local j = s:find("'", i + 1, true)
      if not j then
        errors.throw("proc", "niezamknięty cudzysłów ' w: " .. s)
      end
      cur[#cur + 1] = s:sub(i + 1, j - 1)
      inword, i = true, j
    elseif c == '"' then
      local buf, j = {}, i + 1
      while true do
        local d = s:sub(j, j)
        if d == "" then
          errors.throw("proc", 'niezamknięty cudzysłów " w: ' .. s)
        elseif d == '"' then
          break
        elseif d == "\\" and s:sub(j + 1, j + 1):match('[\\"$`]') then
          buf[#buf + 1] = s:sub(j + 1, j + 1)
          j = j + 2
        else
          buf[#buf + 1] = d
          j = j + 1
        end
      end
      cur[#cur + 1] = table.concat(buf)
      inword, i = true, j
    elseif c == "\\" and i < n then
      cur[#cur + 1] = s:sub(i + 1, i + 1)
      inword, i = true, i + 1
    else
      cur[#cur + 1] = c
      inword = true
    end
    i = i + 1
  end
  push()
  return out
end

--- Cytuje napis dla /bin/sh (tylko do świadomego użycia z proc.shell lub do logów).
function M.quote(s)
  s = tostring(s)
  if s ~= "" and s:match("^[%w@%%+=:,./-]+$") then
    return s
  end
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

local function normalize(cmd)
  if type(cmd) == "string" then
    cmd = M.split(cmd)
  end
  if type(cmd) ~= "table" or #cmd == 0 then
    errors.throw("proc", "polecenie musi być niepustą listą argv lub napisem")
  end
  local argv = {}
  for i, a in ipairs(cmd) do
    local t = type(a)
    if t == "number" then
      a = tostring(a)
    elseif t ~= "string" then
      errors.throw("proc", ("argument #%d polecenia ma zły typ: %s"):format(i, t))
    end
    argv[i] = a
  end
  return argv
end

local function describe(argv)
  local q = {}
  for i, a in ipairs(argv) do
    q[i] = M.quote(a)
  end
  return table.concat(q, " ")
end

local signal_numbers = core.signals

local function signo(s)
  if type(s) == "number" then
    return s
  end
  local n = signal_numbers[tostring(s):upper():gsub("^SIG", "")]
  if not n then
    errors.throw("proc", "nieznany sygnał: " .. tostring(s))
  end
  return n
end

-- ---------------------------------------------------------------- wynik

local Result = {}
Result.__index = Result
Result.__tostring = function(r)
  return r.out or ""
end

--- Stdout bez końcowych znaków nowej linii (jak `$(...)`).
function Result:text()
  return ((self.out or ""):gsub("\n+$", ""))
end
function Result:lines()
  return text.to_lines(self.out or "")
end
function Result:json()
  return json.decode(self.out or "")
end

local function make_spec(argv, opts)
  local env
  if opts.env then
    env = {}
    for k, v in pairs(opts.env) do
      env[k] = (v ~= false) and tostring(v) or false
    end
  end
  return { argv = argv, env = env, env_clear = opts.clean_env or nil, cwd = opts.cwd }
end

local MODES = { inherit = true, null = true, pipe = true }

local function core_opts(opts)
  local o = { stdin = opts.stdin, stdout = opts.stdout, stderr = opts.stderr, input = opts.input }
  if opts.quiet then
    o.stdout, o.stderr = o.stdout or "null", o.stderr or "null"
  end
  if opts.capture == true then
    o.stdout, o.stderr = o.stdout or "pipe", o.stderr or "pipe"
  elseif opts.capture == "stdout" then
    o.stdout = o.stdout or "pipe"
  elseif opts.capture ~= nil and opts.capture ~= false then
    errors.throw("proc", "opcja capture musi być true, false lub \"stdout\"")
  end
  for _, k in ipairs({ "stdin", "stdout" }) do
    if o[k] ~= nil and not MODES[o[k]] then
      errors.throw("proc", ("zły tryb %s: %s"):format(k, tostring(o[k])))
    end
  end
  if o.stderr ~= nil and not (MODES[o.stderr] or o.stderr == "stdout") then
    errors.throw("proc", "zły tryb stderr: " .. tostring(o.stderr))
  end
  return o
end

local function is_pipeline(cmd)
  return type(cmd) == "table" and type(cmd[1]) == "table"
end

local function fail_message(res)
  local what = res.signal and ("zabity sygnałem " .. res.signal) or ("kod wyjścia " .. tostring(res.code))
  local msg = ("polecenie nie powiodło się (%s): %s"):format(what, describe(res.failed_argv or res.argv))
  if res.err and res.err ~= "" then
    local e = text.trim(res.err)
    if #e > 600 then
      e = e:sub(1, 600) .. "…"
    end
    msg = msg .. "\n" .. e
  end
  return msg
end

local function evaluate(argvs, raw, opts)
  local res = setmetatable({
    argv = #argvs == 1 and argvs[1] or nil,
    argvs = argvs,
    out = raw.out,
    err = raw.err,
    stages = raw.stages,
  }, Result)
  local failed_idx
  local pipefail = opts.pipefail ~= false
  for i, st in ipairs(raw.stages) do
    st.code = st.code or (st.signal and 128 + st.signal) or 0
    local bad = st.code ~= 0 or st.signal ~= nil
    if bad and (pipefail or i == #raw.stages) then
      failed_idx = failed_idx or i
    end
  end
  local last = raw.stages[#raw.stages]
  local shown = failed_idx and raw.stages[failed_idx] or last
  res.code, res.signal = shown.code, shown.signal
  res.ok = failed_idx == nil
  res.failed_argv = failed_idx and argvs[failed_idx] or nil
  return res
end

-- ---------------------------------------------------------------- API

--- run(cmd, opts) -> Result {ok, code, signal, out, err, argv, stages}
function M.run(cmd, opts)
  opts = opts or {}
  local argvs, specs = {}, {}
  if is_pipeline(cmd) then
    for i, c in ipairs(cmd) do
      argvs[i] = normalize(c)
      specs[i] = make_spec(argvs[i], opts)
    end
  else
    argvs[1] = normalize(cmd)
    specs[1] = make_spec(argvs[1], opts)
  end
  io.stdout:flush()
  io.stderr:flush()
  local raw, msg, errno = core.exec(specs, core_opts(opts))
  if not raw then
    errors.throw("spawn", msg, { argv = argvs[1], errno = errno })
  end
  local res = evaluate(argvs, raw, opts)
  if not res.ok and opts.check ~= false then
    errors.throw("proc", fail_message(res), {
      argv = res.failed_argv or res.argv, code = res.code, signal = res.signal,
      out = res.out, err = res.err, result = res,
    })
  end
  return res
end

M.pipe = M.run

--- capture(cmd, opts) -> stdout bez końcowych newline'ów, Result. stderr domyślnie dziedziczony.
function M.capture(cmd, opts)
  opts = setmetatable({ capture = "stdout" }, { __index = opts })
  local res = M.run(cmd, opts)
  return res:text(), res
end

--- lines(cmd, opts) -> lista linii stdout.
function M.lines(cmd, opts)
  local _, res = M.capture(cmd, opts)
  return res:lines(), res
end

--- json(cmd, opts) -> zdekodowany stdout.
function M.json(cmd, opts)
  local _, res = M.capture(cmd, opts)
  return res:json(), res
end

--- shell("a | b > c"): świadome wyjście awaryjne przez /bin/sh -c (cytowanie na Twojej głowie).
function M.shell(script, opts)
  return M.run({ "/bin/sh", "-c", script }, opts)
end

--- which("git") -> pełna ścieżka lub nil.
function M.which(name)
  local function ok(p)
    local st = core.stat(p, true)
    return st ~= nil and st.type == "file" and core.access(p, "x")
  end
  if name:find("/", 1, true) then
    return ok(name) and name or nil
  end
  for dir in (core.getenv("PATH") or ""):gmatch("[^:]+") do
    local p = dir .. "/" .. name
    if ok(p) then
      return p
    end
  end
  return nil
end

--- exec(cmd, opts): zastępuje bieżący proces (jak `exec` w shellu). Nie wraca, chyba że błąd.
function M.exec(cmd, opts)
  opts = opts or {}
  local argv = normalize(cmd)
  io.stdout:flush()
  io.stderr:flush()
  local _, msg, errno = core.exec_replace(make_spec(argv, opts))
  errors.throw("spawn", msg, { argv = argv, errno = errno })
end

-- ---------------------------------------------------------------- procesy w tle

local Child = {}
Child.__index = Child

--- spawn(cmd, {stdin,stdout,stderr = "inherit"|"null"|"pipe", env, cwd}) -> Child
function M.spawn(cmd, opts)
  opts = opts or {}
  local argv = normalize(cmd)
  io.stdout:flush()
  io.stderr:flush()
  local h, msg, errno = core.spawn(make_spec(argv, opts), { stdin = opts.stdin, stdout = opts.stdout, stderr = opts.stderr })
  if not h then
    errors.throw("spawn", msg, { argv = argv, errno = errno })
  end
  return setmetatable({ h = h, argv = argv, buf = "" }, Child)
end

function Child:pid()
  return self.h:pid()
end

--- wait({check=true}) -> kod wyjścia, sygnał
function Child:wait(opts)
  local code, signal = self.h:wait()
  local c = code or (signal and 128 + signal) or 0
  if (c ~= 0) and not (opts and opts.check == false) then
    errors.throw("proc", fail_message({ argv = self.argv, code = c, signal = signal }), { argv = self.argv, code = c, signal = signal })
  end
  return c, signal
end

--- Zwraca false, jeśli proces jeszcze działa; inaczej kod, sygnał.
function Child:try_wait()
  local code, signal = self.h:try_wait()
  if code == false then
    return false
  end
  return code or (signal and 128 + signal) or 0, signal
end

function Child:kill(sig)
  local ok, msg = self.h:kill(sig and signo(sig) or nil)
  if not ok then
    errors.throw("proc", "kill: " .. msg, { argv = self.argv })
  end
end

function Child:write(data)
  local ok, msg = self.h:write(data)
  if not ok then
    errors.throw("proc", "write: " .. msg, { argv = self.argv })
  end
  return self
end

function Child:close_stdin()
  self.h:close_stdin()
  return self
end

function Child:read(n)
  local v, msg = self.h:read(n)
  if v == nil and msg then
    errors.throw("proc", "read: " .. msg, { argv = self.argv })
  end
  return v
end

function Child:read_all()
  local v, msg = self.h:read_all()
  if v == nil then
    errors.throw("proc", "read_all: " .. tostring(msg), { argv = self.argv })
  end
  return self.buf .. v
end

function Child:read_err_all()
  local v, msg = self.h:read_err_all()
  if v == nil then
    errors.throw("proc", "read_err_all: " .. tostring(msg), { argv = self.argv })
  end
  return v
end

--- Iterator po liniach stdout (strumieniowo, np. `tail -f`).
function Child:lines()
  return function()
    while true do
      local nl = self.buf:find("\n", 1, true)
      if nl then
        local line = self.buf:sub(1, nl - 1)
        self.buf = self.buf:sub(nl + 1)
        return (line:gsub("\r$", ""))
      end
      local chunk = self.h:read(4096)
      if chunk == nil then
        if self.buf ~= "" then
          local line = self.buf
          self.buf = ""
          return line
        end
        return nil
      end
      self.buf = self.buf .. chunk
    end
  end
end

M.Result = Result
return M
