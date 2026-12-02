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
  return { argv = argv, env = env, env_clear = opts.clean_env or nil, cwd = opts.cwd, setsid = opts.setsid or nil }
end

local MODES = { inherit = true, null = true, pipe = true }

local function core_opts(opts)
  local o = { stdin = opts.stdin, stdout = opts.stdout, stderr = opts.stderr, input = opts.input }
  if opts.timeout ~= nil then
    if type(opts.timeout) ~= "number" or opts.timeout < 0 then
      errors.throw("proc", "opcja timeout musi być liczbą sekund >= 0")
    end
    o.timeout = opts.timeout
    o.kill_after = opts.kill_after
    o.timeout_signal = opts.timeout_signal and signo(opts.timeout_signal) or nil
  end
  o.pgroup = opts.pgroup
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
  if raw.timed_out then
    -- jak timeout(1): kod 124, ale zachowujemy sygnał, którym zabito proces
    res.timed_out = true
    res.ok = false
    res.code = 124
    res.failed_argv = res.failed_argv or argvs[1]
  end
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
  if res.timed_out and opts.check ~= false then
    errors.throw("timeout", ("polecenie przekroczyło limit czasu (%s s): %s"):format(tostring(opts.timeout), describe(res.failed_argv or res.argv)), {
      argv = res.failed_argv or res.argv, code = 124, signal = res.signal, timeout = opts.timeout,
      out = res.out, err = res.err, result = res,
    })
  end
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

--- spawn(cmd, {stdin,stdout,stderr = "inherit"|"null"|"pipe", env, cwd, pgroup, setsid}) -> Child
function M.spawn(cmd, opts)
  opts = opts or {}
  local argv = normalize(cmd)
  io.stdout:flush()
  io.stderr:flush()
  local h, msg, errno = core.spawn(make_spec(argv, opts), {
    stdin = opts.stdin, stdout = opts.stdout, stderr = opts.stderr, pgroup = opts.pgroup,
  })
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

--- wait_timeout(sekundy) -> false (nadal działa) albo kod, sygnał
function Child:wait_timeout(secs)
  local code, signal = self.h:wait_timeout(secs)
  if code == false then
    return false
  end
  return code or (signal and 128 + signal) or 0, signal
end

--- Sygnał do całej grupy procesów (wymaga spawn z pgroup = true albo setsid = true).
function Child:kill_group(sig)
  local ok, msg = self.h:kill_group(sig and signo(sig) or nil)
  if not ok then
    errors.throw("proc", "kill_group: " .. msg, { argv = self.argv })
  end
end

--- Czyta do n bajtów ze stderr (nil = EOF).
function Child:read_err(n)
  local v, msg = self.h:read_err(n)
  if v == nil and msg then
    errors.throw("proc", "read_err: " .. msg, { argv = self.argv })
  end
  return v
end

function Child:close_out()
  self.h:close_out()
end

function Child:close_err()
  self.h:close_err()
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

-- ---------------------------------------------------------------- poll / wait_any / wait_all

--- poll(elementy, timeout) -> lista indeksów gotowych do odczytu (bez blokowania), przerwane
-- elementy: lista Child (stdout) albo {Child, "out"|"err"}; Pty też. timeout w sekundach (nil = bez limitu).
function M.poll(items, timeout)
  local raw = {}
  for i, it in ipairs(items) do
    local obj, which = it, "out"
    if getmetatable(it) == nil and type(it) == "table" and it[1] ~= nil and type(it[1]) == "table" then
      obj, which = it[1], it[2] or "out"
    end
    raw[i] = { obj.h, which }
  end
  return core.poll(raw, timeout)
end

--- wait_any(dzieci, timeout) -> indeks, kod, sygnał (pierwszy zakończony) | nil po przekroczeniu timeoutu
function M.wait_any(children, timeout)
  local deadline = timeout and (core.monotonic() + timeout) or nil
  local step = 0.001
  while true do
    for i, c in ipairs(children) do
      local code, sig = c:try_wait()
      if code ~= false then
        return i, code, sig
      end
    end
    local wait = step
    if deadline then
      local left = deadline - core.monotonic()
      if left <= 0 then
        return nil
      end
      wait = math.min(wait, left)
    end
    core.poll({}, wait)
    step = math.min(step * 2, 0.02)
  end
end

--- wait_all(dzieci, {check=true}) -> lista {code=, signal=} w kolejności dzieci
function M.wait_all(children, opts)
  local out = {}
  for i, c in ipairs(children) do
    local code, sig = c:wait({ check = false })
    out[i] = { code = code, signal = sig }
  end
  if not (opts and opts.check == false) then
    for i, r in ipairs(out) do
      if r.code ~= 0 then
        errors.throw("proc", fail_message({ argv = children[i].argv, code = r.code, signal = r.signal }), {
          argv = children[i].argv, code = r.code, signal = r.signal,
        })
      end
    end
  end
  return out
end

-- ---------------------------------------------------------------- PTY

local Pty = {}
Pty.__index = Pty

--- pty(cmd, {rows=24, cols=80, env, cwd}) -> Pty. Proces dostaje terminal sterujący (ssh, sudo, REPL-e, less...).
function M.pty(cmd, opts)
  opts = opts or {}
  local argv = normalize(cmd)
  io.stdout:flush()
  io.stderr:flush()
  local h, msg, errno = core.pty_spawn(make_spec(argv, opts), { rows = opts.rows, cols = opts.cols })
  if not h then
    errors.throw("spawn", msg, { argv = argv, errno = errno })
  end
  return setmetatable({ h = h, argv = argv, buf = "" }, Pty)
end

function Pty:pid()
  return self.h:pid()
end

--- read(n, timeout) -> napis | false (timeout) | nil (koniec — proces zamknął terminal)
function Pty:read(n, timeout)
  if self.buf ~= "" then
    local take = n and math.min(n, #self.buf) or #self.buf
    local out = self.buf:sub(1, take)
    self.buf = self.buf:sub(take + 1)
    return out
  end
  local v, msg = self.h:read(n, timeout)
  if v == nil and msg then
    errors.throw("proc", "pty read: " .. msg, { argv = self.argv })
  end
  return v
end

function Pty:write(data)
  local ok, msg = self.h:write(data)
  if not ok then
    errors.throw("proc", "pty write: " .. msg, { argv = self.argv })
  end
  return self
end

--- send("ls") == write("ls\n")
function Pty:send(line)
  return self:write(line .. "\n")
end

function Pty:resize(rows, cols)
  local ok, msg = self.h:resize(rows, cols)
  if not ok then
    errors.throw("proc", "pty resize: " .. msg, { argv = self.argv })
  end
  return self
end

--- expect(wzorzec, {timeout=10, regex=false}) -> dopasowanie, tekst_przed_nim
-- Czyta wyjście aż pojawi się wzorzec (dosłownie albo regex). Nadmiar zostaje w buforze.
-- Błąd "timeout" po przekroczeniu czasu, błąd "proc" gdy proces zakończył wyjście bez wzorca.
function Pty:expect(pattern, opts)
  opts = opts or {}
  local timeout = opts.timeout or 10
  local deadline = core.monotonic() + timeout
  local rx = opts.regex and require("legendaryos.re").compile(pattern, opts.flags) or nil
  while true do
    local s, e
    if rx then
      local m = rx:match(self.buf)
      if m then s, e = m.start, m.finish end
    else
      s, e = self.buf:find(pattern, 1, true)
    end
    if s then
      local before, matched = self.buf:sub(1, s - 1), self.buf:sub(s, e)
      self.buf = self.buf:sub(e + 1)
      return matched, before
    end
    local left = deadline - core.monotonic()
    if left <= 0 then
      errors.throw("timeout", ("expect: nie doczekano się '%s' w %s s"):format(tostring(pattern), tostring(timeout)), {
        argv = self.argv, buffer = self.buf, code = 124,
      })
    end
    local chunk, msg = self.h:read(4096, left)
    if chunk == nil then
      if msg then errors.throw("proc", "pty read: " .. msg, { argv = self.argv }) end
      errors.throw("proc", ("expect: proces zakończył wyjście bez '%s'"):format(tostring(pattern)), { argv = self.argv, buffer = self.buf })
    elseif chunk ~= false then
      self.buf = self.buf .. chunk
    end
  end
end

--- read_all({timeout}) -> całe wyjście do końca procesu (albo do timeoutu)
function Pty:read_all(opts)
  local timeout = opts and opts.timeout
  local deadline = timeout and (core.monotonic() + timeout) or nil
  local parts = { self.buf }
  self.buf = ""
  while true do
    local left = deadline and math.max(0, deadline - core.monotonic()) or nil
    local chunk = self.h:read(4096, left)
    if chunk == nil then break end
    if chunk == false then break end
    parts[#parts + 1] = chunk
  end
  return table.concat(parts)
end

function Pty:wait(opts)
  local code, signal = self.h:wait()
  local c = code or (signal and 128 + signal) or 0
  if c ~= 0 and not (opts and opts.check == false) then
    errors.throw("proc", fail_message({ argv = self.argv, code = c, signal = signal }), { argv = self.argv, code = c, signal = signal })
  end
  return c, signal
end

function Pty:try_wait()
  local code, signal = self.h:try_wait()
  if code == false then return false end
  return code or (signal and 128 + signal) or 0, signal
end

function Pty:kill(sig)
  self.h:kill(sig and signo(sig) or nil)
end

function Pty:kill_group(sig)
  self.h:kill_group(sig and signo(sig) or nil)
end

function Pty:close()
  self.h:close()
end
Pty.__close = function(p)
  pcall(p.close, p)
end

M.Pty = Pty

-- ---------------------------------------------------------------- równoległość (patrz legendaryos.pool)

--- pool(opts) -> Pool; parallel(polecenia, opts) -> lista Result. Zob. lua/legendaryos/pool.lua
function M.pool(opts)
  return require("legendaryos.pool").new(opts)
end

function M.parallel(cmds, opts)
  return require("legendaryos.pool").parallel(cmds, opts)
end

M.Result = Result
return M
