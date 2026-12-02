local core = require("legendaryos.core")
local errors = require("legendaryos.errors")
local proc = require("legendaryos.proc")

--- Pula procesów: równoległe uruchamianie poleceń z limitem współbieżności, przechwytywaniem wyjścia,
-- timeoutami i (opcjonalnie) fail_fast. Jeden wątek, jedno poll(2) na wszystkich potokach — bez zakleszczeń.
--
--   local res = L.proc.parallel({ "sleep 1", { "echo", "hej" } }, { jobs = 4 })
--   local pool = L.proc.pool({ jobs = 2, timeout = 30 }); pool:submit({ "make", "-j1" }); pool:wait_all()
local M = {}

local Pool = {}
Pool.__index = Pool

--- new(opts) -> Pool
-- opts: jobs=liczba CPU, check=true (wait_all rzuca błąd, gdy któreś polecenie zawiodło), fail_fast=false,
--       oraz domyślne opcje zadań: capture=true, stdin="null", timeout, kill_after, env, cwd, clean_env, on_output, on_done
function M.new(opts)
  opts = opts or {}
  return setmetatable({
    jobs = opts.jobs or core.ncpu(),
    opts = opts,
    queue = {},
    running = {},
    done_queue = {},
    all = {},
    seq = 0,
    cancelled = false,
  }, Pool)
end

local function job_opts(pool, o)
  return setmetatable(o or {}, { __index = pool.opts })
end

local function finish(pool, j, code, sig)
  for i, r in ipairs(pool.running) do
    if r == j then
      table.remove(pool.running, i)
      break
    end
  end
  local timed_out = j.timed_out or false
  local res = setmetatable({
    id = j.id,
    argv = j.argv,
    ok = code == 0 and not timed_out,
    code = timed_out and 124 or code,
    signal = sig,
    out = table.concat(j.out),
    err = table.concat(j.err),
    timed_out = timed_out,
    duration = core.monotonic() - j.t0,
  }, proc.Result)
  j.result = res
  j.state = "done"
  pool.done_queue[#pool.done_queue + 1] = res
  local cb = j.opts.on_done
  if cb then
    cb(res)
  end
  if not res.ok and pool.opts.fail_fast then
    pool:cancel()
  end
end

local function start(pool, j)
  local o = j.opts
  local capture = o.capture ~= false
  local stdin = o.stdin or "null"
  if o.input ~= nil then
    stdin = "pipe"
  end
  local ok, child = pcall(proc.spawn, j.cmd, {
    stdin = stdin,
    stdout = capture and "pipe" or (o.stdout or "inherit"),
    stderr = capture and "pipe" or (o.stderr or "inherit"),
    env = o.env, cwd = o.cwd, clean_env = o.clean_env,
    pgroup = o.pgroup or o.timeout ~= nil or nil, setsid = o.setsid,
  })
  j.t0 = core.monotonic()
  j.out, j.err = {}, {}
  if not ok then
    -- błąd uruchomienia (np. brak programu) = zakończone niepowodzeniem zadanie, nie wyjątek puli
    j.argv = type(j.cmd) == "table" and j.cmd or { tostring(j.cmd) }
    j.err[1] = tostring(child) .. "\n"
    pool.running[#pool.running + 1] = j
    finish(pool, j, 127, nil)
    return
  end
  j.child = child
  j.argv = child.argv
  j.open_out, j.open_err = capture, capture
  j.state = "running"
  if o.timeout then
    j.deadline = j.t0 + o.timeout
  end
  if o.input ~= nil then
    child:write(o.input):close_stdin()
  end
  pool.running[#pool.running + 1] = j
end

local function fill(pool)
  while not pool.cancelled and #pool.running < pool.jobs and #pool.queue > 0 do
    local j = table.remove(pool.queue, 1)
    start(pool, j)
  end
end

local function consume(j, which)
  local h = j.child.h
  local chunk, msg
  if which == "out" then
    chunk, msg = h:read(65536)
  else
    chunk, msg = h:read_err(65536)
  end
  if chunk == nil then
    if which == "out" then j.open_out = false else j.open_err = false end
    return
  end
  local buf = which == "out" and j.out or j.err
  buf[#buf + 1] = chunk
  local cb = j.opts.on_output
  if cb then
    cb(j, which, chunk)
  end
end

-- po zakończeniu procesu wybierz to, co jeszcze leży w potokach (bez blokowania)
local function drain(j)
  for _ = 1, 1024 do
    local items = {}
    if j.open_out then items[#items + 1] = { j.child.h, "out" } end
    if j.open_err then items[#items + 1] = { j.child.h, "err" } end
    if #items == 0 then return end
    local ready = core.poll(items, 0)
    if #ready == 0 then return end
    for _, idx in ipairs(ready) do
      consume(j, items[idx][2])
    end
  end
end

--- submit(polecenie, opcje) -> job (tabela; wynik w job.result po zakończeniu)
-- polecenie: napis lub lista argv. opcje jak w new() + input="tekst na stdin".
function Pool:submit(cmd, o)
  self.seq = self.seq + 1
  local j = { id = self.seq, cmd = cmd, opts = job_opts(self, o), state = "queued" }
  self.queue[#self.queue + 1] = j
  self.all[#self.all + 1] = j
  fill(self)
  return j
end

--- Liczba zadań czekających lub działających.
function Pool:pending()
  return #self.queue + #self.running
end

--- step(timeout) -> true, gdy cokolwiek jeszcze działa lub czeka. Jedna iteracja pętli zdarzeń.
function Pool:step(timeout)
  fill(self)
  if #self.running == 0 then
    return #self.queue > 0
  end
  local items, owners = {}, {}
  for _, j in ipairs(self.running) do
    if j.open_out then
      items[#items + 1] = { j.child.h, "out" }
      owners[#owners + 1] = { j, "out" }
    end
    if j.open_err then
      items[#items + 1] = { j.child.h, "err" }
      owners[#owners + 1] = { j, "err" }
    end
  end
  local wait = math.min(timeout or 0.05, 0.05)
  local ready = core.poll(items, wait)
  for _, idx in ipairs(ready) do
    local j, which = owners[idx][1], owners[idx][2]
    if j.state == "running" then
      consume(j, which)
    end
  end
  local now = core.monotonic()
  local snapshot = { table.unpack(self.running) }
  for _, j in ipairs(snapshot) do
    if j.deadline and now >= j.deadline and not j.term_at then
      j.timed_out, j.term_at = true, now
      pcall(j.child.kill_group, j.child, j.opts.timeout_signal or "TERM")
    elseif j.term_at and not j.kill_sent and now - j.term_at >= (j.opts.kill_after or 2) then
      j.kill_sent = true
      pcall(j.child.kill_group, j.child, "KILL")
    end
    local code, sig = j.child:try_wait()
    if code ~= false then
      drain(j)
      finish(self, j, code, sig)
    end
  end
  fill(self)
  return #self.running > 0 or #self.queue > 0
end

--- wait_any(timeout) -> Result następnego zakończonego zadania | nil (timeout albo nic już nie zostało)
function Pool:wait_any(timeout)
  local deadline = timeout and (core.monotonic() + timeout) or nil
  while true do
    if #self.done_queue > 0 then
      return table.remove(self.done_queue, 1)
    end
    if not self:step(deadline and math.max(0, deadline - core.monotonic()) or nil) and #self.done_queue == 0 then
      return nil
    end
    if deadline and core.monotonic() >= deadline and #self.done_queue == 0 then
      return nil
    end
  end
end

--- cancel(): zabija działające zadania i porzuca kolejkę.
function Pool:cancel()
  self.cancelled = true
  for _, j in ipairs({ table.unpack(self.queue) }) do
    j.state = "cancelled"
  end
  self.queue = {}
  for _, j in ipairs({ table.unpack(self.running) }) do
    pcall(j.child.kill_group, j.child, "KILL")
    pcall(j.child.kill, j.child, "KILL")
  end
end

--- results() -> lista Result w kolejności zgłoszenia (pomija anulowane/niezakończone)
function Pool:results()
  local out = {}
  for _, j in ipairs(self.all) do
    if j.result then
      out[#out + 1] = j.result
    end
  end
  return out
end

local function describe(argv)
  local q = {}
  for i, a in ipairs(argv or {}) do
    q[i] = proc.quote(a)
  end
  return table.concat(q, " ")
end

--- wait_all({check=<z new>}) -> lista Result w kolejności zgłoszenia.
-- Przy check (domyślnie true) rzuca błąd "proc" po zakończeniu wszystkich zadań, jeśli któreś zawiodło.
function Pool:wait_all(o)
  while self:step() do
  end
  while #self.running > 0 do
    self:step()
  end
  local results = self:results()
  local check = o and o.check
  if check == nil then
    check = self.opts.check ~= false
  end
  if check then
    local bad = {}
    for _, r in ipairs(results) do
      if not r.ok then
        bad[#bad + 1] = r
      end
    end
    if #bad > 0 then
      local lines = {}
      for _, r in ipairs(bad) do
        lines[#lines + 1] = ("  - %s (%s)"):format(describe(r.argv), r.timed_out and "timeout" or ("kod " .. tostring(r.code)))
      end
      errors.throw("proc", ("%d z %d poleceń nie powiodło się:\n%s"):format(#bad, #results, table.concat(lines, "\n")), {
        results = results, failed = bad, code = bad[1].code,
      })
    end
  end
  return results
end

--- parallel(polecenia, opts) -> lista Result w kolejności poleceń.
-- Element listy to polecenie (napis/argv) albo {cmd = ..., timeout = ..., env = ...} z opcjami tylko dla niego.
function M.parallel(cmds, opts)
  local pool = M.new(opts)
  for _, c in ipairs(cmds) do
    if type(c) == "table" and c.cmd ~= nil then
      local o = {}
      for k, v in pairs(c) do
        if k ~= "cmd" then o[k] = v end
      end
      pool:submit(c.cmd, o)
    else
      pool:submit(c)
    end
  end
  return pool:wait_all()
end

M.Pool = Pool
return M
