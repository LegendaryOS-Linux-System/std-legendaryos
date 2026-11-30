return function(H)
  local sig = require("legendaryos.sig")
  local proc = require("legendaryos.proc")
  local core = require("legendaryos.core")
  local test, eq = H.test, H.eq

  test("on + poll", function()
    local got = {}
    sig.on("USR1", function(n) got[#got + 1] = n end)
    sig.send(core.getpid(), "USR1")
    eq(sig.poll(), { "USR1" }); eq(got, { "USR1" })
    eq(sig.poll(), {})
    sig.reset("USR1")
  end)

  test("sleep przerwany sygnałem", function()
    local got
    sig.on("USR2", function(n) got = n end)
    local p = proc.spawn({ "sh", "-c", "sleep 0.2; kill -USR2 " .. core.getpid() })
    local t0 = core.monotonic()
    local completed = sig.sleep(10)
    eq(completed, false); eq(got, "USR2")
    H.truthy(core.monotonic() - t0 < 5)
    p:wait(); sig.reset("USR2")
  end)

  test("ignore / reset / błędy", function()
    sig.ignore("USR1"); sig.send(core.getpid(), "USR1"); sig.reset("USR1")
    H.raises(function() sig.send(core.getpid(), "NIEZNANY") end, "sig")
    H.raises(function() sig.send(2 ^ 30 | 0, "TERM") end, "sig")
    H.truthy(core.sleep(0.01))
  end)
end
