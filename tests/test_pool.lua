return function(H)
  local proc = require("legendaryos.proc")
  local core = require("legendaryos.core")
  local errors = require("legendaryos.errors")
  local test, eq = H.test, H.eq

  local function sh(cmd)
    return { "sh", "-c", cmd }
  end

  local function elapsed(fn)
    local t0 = core.monotonic()
    local r = table.pack(fn())
    return core.monotonic() - t0, table.unpack(r, 1, r.n)
  end

  test("timeout: run zabija proces i rzuca błąd rodzaju timeout (kod 124)", function()
    local dt, e = elapsed(function()
      return H.raises(function() proc.run({ "sleep", "30" }, { timeout = 0.2 }) end, "timeout", "limit czasu")
    end)
    eq(e.code, 124); eq(e.timeout, 0.2); eq(e.argv, { "sleep", "30" })
    H.truthy(dt < 5, "trwało " .. dt)
  end)

  test("timeout z check=false zwraca wynik z timed_out i sygnałem", function()
    local r = proc.run({ "sleep", "30" }, { timeout = 0.2, check = false, capture = true })
    eq(r.timed_out, true); eq(r.ok, false); eq(r.code, 124); eq(r.signal, 15)
    local r2 = proc.run({ "echo", "ok" }, { timeout = 5, capture = true })
    eq(r2.timed_out, nil); eq(r2.ok, true); eq(r2.out, "ok\n")
  end)

  test("timeout zabija całą grupę (potomków), także trzymających potok", function()
    local dt, r = elapsed(function()
      return proc.run({ "sh", "-c", "sleep 30 & sleep 30" }, { timeout = 0.3, kill_after = 0.3, check = false, capture = true })
    end)
    eq(r.timed_out, true); H.truthy(dt < 5, "trwało " .. dt)
  end)

  test("timeout: proces ignorujący TERM dostaje KILL po kill_after", function()
    local dt, r = elapsed(function()
      return proc.run({ "sh", "-c", "trap '' TERM; sleep 30" }, { timeout = 0.2, kill_after = 0.3, check = false, capture = true })
    end)
    eq(r.timed_out, true); eq(r.signal, 9); H.truthy(dt < 5, "trwało " .. dt)
  end)

  test("timeout_signal, walidacja opcji, pipeline z timeoutem", function()
    local r = proc.run({ "sleep", "30" }, { timeout = 0.2, timeout_signal = "INT", check = false })
    eq(r.signal, 2)
    H.raises(function() proc.run("true", { timeout = -1 }) end, "proc")
    H.raises(function() proc.run("true", { timeout = "x" }) end, "proc")
    local p = proc.pipe({ { "yes" }, { "sleep", "30" } }, { timeout = 0.2, check = false, capture = true })
    eq(p.timed_out, true)
  end)

  test("pgroup/setsid: spawn + kill_group + wait_timeout", function()
    local c = proc.spawn({ "sh", "-c", "sleep 30 & sleep 30" }, { pgroup = true })
    eq(c:wait_timeout(0.05), false)
    c:kill_group("KILL")
    local code, sig = c:wait_timeout(5)
    eq(code, 137); eq(sig, 9)
    local s = proc.spawn({ "sleep", "30" }, { setsid = true })
    s:kill_group("TERM"); eq(s:wait({ check = false }), 143)
    local plain = proc.spawn({ "sleep", "30" })
    H.raises(function() plain:kill_group() end, "proc", "grup")
    plain:kill("KILL"); plain:wait({ check = false })
  end)

  test("poll + read/read_err na stdout i stderr jednocześnie", function()
    local c = proc.spawn({ "sh", "-c", "echo out; echo err >&2; sleep 0.1; echo out2" }, { stdout = "pipe", stderr = "pipe" })
    local got_out, got_err = {}, {}
    local open = { out = true, err = true }
    while open.out or open.err do
      local items = {}
      if open.out then items[#items + 1] = { c, "out" } end
      if open.err then items[#items + 1] = { c, "err" } end
      local ready = proc.poll(items, 5)
      H.truthy(#ready >= 1, "poll zwrócił pusto")
      for _, i in ipairs(ready) do
        local which = items[i][2]
        local chunk = which == "out" and c:read(100) or c:read_err(100)
        if chunk == nil then open[which] = false else (which == "out" and got_out or got_err)[#(which == "out" and got_out or got_err) + 1] = chunk end
      end
    end
    eq(table.concat(got_out), "out\nout2\n"); eq(table.concat(got_err), "err\n"); c:wait()
  end)

  test("poll: timeout zwraca pustą listę, pusta lista elementów to sleep", function()
    local c = proc.spawn({ "sleep", "1" }, { stdout = "pipe" })
    local dt, ready = elapsed(function() return proc.poll({ c }, 0.1) end)
    eq(#ready, 0); H.truthy(dt >= 0.09 and dt < 0.8, "dt " .. dt)
    local dt2 = elapsed(function() proc.poll({}, 0.1) end)
    H.truthy(dt2 >= 0.09, "sleep " .. dt2)
    c:kill("KILL"); c:wait({ check = false })
  end)

  test("wait_any / wait_all", function()
    local a = proc.spawn({ "sleep", "0.3" }); local b = proc.spawn({ "sh", "-c", "exit 3" }); local c = proc.spawn({ "sleep", "30" })
    local i, code = proc.wait_any({ a, b, c }, 5)
    eq(i, 2); eq(code, 3)
    eq(proc.wait_any({ c }, 0.1), nil)
    local i2, code2 = proc.wait_any({ a, c }, 5); eq({ i2, code2 }, { 1, 0 })
    c:kill("KILL")
    local res = proc.wait_all({ c }, { check = false }); eq(res[1].signal, 9)
    local d = proc.spawn({ "true" }); local e = proc.spawn({ "false" })
    local err = H.raises(function() proc.wait_all({ d, e }) end, "proc")
    eq(err.code, 1)
  end)

  test("parallel: kolejność wyników, stdout/stderr, limit współbieżności", function()
    local dt, res = elapsed(function()
      return proc.parallel({ sh("sleep 0.3; echo a"), sh("sleep 0.3; echo b"), sh("sleep 0.3; echo c"), sh("echo d >&2") }, { jobs = 2 })
    end)
    eq(#res, 4); eq(res[1].out, "a\n"); eq(res[3].out, "c\n"); eq(res[4].err, "d\n"); eq(res[4].out, "")
    H.truthy(dt >= 0.55, "limit jobs=2 -> co najmniej 2 tury: " .. dt)
    local dt2 = elapsed(function() proc.parallel({ "sleep 0.4", "sleep 0.4", "sleep 0.4", "sleep 0.4" }, { jobs = 4 }) end)
    H.truthy(dt2 < 1.2, "pełna równoległość: " .. dt2)
    eq(res[1].ok, true); eq(res[1].code, 0); H.truthy(res[1].duration >= 0.25, "duration"); H.truthy(getmetatable(res[1]) == proc.Result, "metatabela Result")
  end)

  test("parallel: duże wyjście nie powoduje zakleszczenia", function()
    local res = proc.parallel({ sh("head -c 300000 /dev/zero | tr '\\0' x"), sh("head -c 200000 /dev/zero | tr '\\0' y >&2") }, { jobs = 2 })
    eq(#res[1].out, 300000); eq(#res[2].err, 200000)
  end)

  test("parallel: błędy, check=false, per-zadanie opcje, timeout, brak programu", function()
    local err = H.raises(function() proc.parallel({ "true", sh("exit 4"), { cmd = "sleep 30", timeout = 0.2 } }, { jobs = 3 }) end, "proc", "2 z 3")
    eq(#err.failed, 2); H.truthy(err.message:find("timeout", 1, true), err.message); H.truthy(err.message:find("kod 4", 1, true), err.message)
    local res = proc.parallel({ sh("exit 4"), { cmd = "sleep 30", timeout = 0.2 }, { "program-ktorego-nie-ma-xyz" }, { cmd = sh("echo $X"), env = { X = "wartość" } } }, { check = false })
    eq(res[1].code, 4); eq(res[2].timed_out, true); eq(res[2].code, 124); eq(res[3].ok, false); eq(res[3].code, 127)
    H.truthy(res[3].err:find("program%-ktorego"), res[3].err); eq(res[4].out, "wartość\n")
    local res2 = proc.parallel({ { cmd = "cat", input = "z stdin" } })
    eq(res2[1].out, "z stdin")
  end)

  test("pool: submit/wait_any/on_done/on_output/pending i fail_fast", function()
    local pool = proc.pool({ jobs = 2 })
    local done, chunks = {}, {}
    local j1 = pool:submit(sh("sleep 0.3; echo wolne"), { on_done = function(r) done[#done + 1] = r.out end })
    pool:submit({ "echo", "szybkie" }, { on_output = function(j, which, c) chunks[#chunks + 1] = which .. ":" .. c end })
    eq(pool:pending(), 2)
    local first = pool:wait_any(5)
    eq(first.out, "szybkie\n"); eq(chunks, { "out:szybkie\n" })
    local second = pool:wait_any(5); eq(second.out, "wolne\n"); eq(done, { "wolne\n" }); eq(j1.result, second)
    eq(pool:wait_any(0.1), nil); eq(pool:pending(), 0); eq(#pool:results(), 2)

    local ff = proc.pool({ jobs = 1, fail_fast = true, check = false })
    ff:submit(sh("exit 1")); ff:submit("sleep 30"); ff:submit("echo nie")
    local dt, res = elapsed(function() return ff:wait_all() end)
    eq(#res, 1); eq(res[1].code, 1); H.truthy(dt < 5, "fail_fast " .. dt)
  end)

  test("pool: uruchamia kolejne zadania w miarę zwalniania slotów", function()
    local pool = proc.pool({ jobs = 1 })
    for i = 1, 4 do pool:submit({ "echo", tostring(i) }) end
    local res = pool:wait_all()
    local outs = {}
    for i, r in ipairs(res) do outs[i] = r.out end
    eq(outs, { "1\n", "2\n", "3\n", "4\n" })
  end)

  test("pool: bez capture dziedziczy wyjście, timeout_signal i kill_after działają", function()
    local pool = proc.pool({ jobs = 2 })
    pool:submit({ "sh", "-c", "trap '' TERM; sleep 30" }, { timeout = 0.2, kill_after = 0.2, capture = false, stdout = "null", stderr = "null" })
    local res = pool:wait_all({ check = false })
    eq(res[1].timed_out, true); eq(res[1].signal, 9); eq(res[1].out, "")
  end)
end
