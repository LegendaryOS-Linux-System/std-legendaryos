return function(H)
  local env = require("legendaryos.env")
  local ctx = require("legendaryos.ctx")
  local errors = require("legendaryos.errors")
  local fs = require("legendaryos.fs")
  local proc = require("legendaryos.proc")
  local test, eq = H.test, H.eq

  test("env get/set/unset/vars", function()
    eq(env.get("LGD_X"), nil); eq(env.get("LGD_X", "dom"), "dom")
    env.set("LGD_X", 5)
    eq(env.get("LGD_X"), "5"); eq(os.getenv("LGD_X"), "5")
    eq(proc.capture({ "sh", "-c", "echo $LGD_X" }), "5", "dziecko dziedziczy")
    env.vars.LGD_Y = "y"; eq(env.vars.LGD_Y, "y"); env.vars.LGD_Y = nil; eq(env.vars.LGD_Y, nil)
    env.unset("LGD_X"); H.truthy(not env.has("LGD_X"))
    H.raises(function() env.require("LGD_NIE_MA") end, "env")
    H.raises(function() env.set("A=B", "x") end, "env")
    H.truthy(env.all().PATH)
  end)

  test("PATH helpers", function()
    local old = env.get("PATH")
    env.prepend_path("/lgd/bin"); eq(env.path()[1], "/lgd/bin")
    env.set("PATH", old)
  end)

  test("with_dir wraca także po błędzie", function()
    local before = fs.cwd()
    eq(ctx.with_dir("/tmp", function() return fs.cwd() end), "/tmp")
    eq(fs.cwd(), before)
    H.raises(function() ctx.with_dir("/tmp", function() error("x") end) end, nil, "x")
    eq(fs.cwd(), before)
    H.raises(function() ctx.with_dir("/nie/ma", function() end) end, "fs")
  end)

  test("with_env", function()
    env.set("LGD_A", "1")
    ctx.with_env({ LGD_A = "2", LGD_B = "3" }, function() eq(env.get("LGD_A"), "2"); eq(env.get("LGD_B"), "3") end)
    eq(env.get("LGD_A"), "1"); eq(env.get("LGD_B"), nil)
    ctx.with_env({ LGD_A = false }, function() eq(env.get("LGD_A"), nil) end)
    eq(env.get("LGD_A"), "1"); env.unset("LGD_A")
  end)

  test("scope/defer LIFO + błędy", function()
    local log = {}
    eq(ctx.scope(function(defer)
      defer(function() log[#log + 1] = 1 end)
      defer(function() log[#log + 1] = 2 end)
      return "wynik"
    end), "wynik")
    eq(log, { 2, 1 })
    log = {}
    H.raises(function() ctx.scope(function(defer) defer(function() log[#log + 1] = "sprzątnięte" end); error("bum") end) end, nil, "bum")
    eq(log, { "sprzątnięte" })
  end)

  test("closer (<close>)", function()
    local n = 0
    do local _ <close> = ctx.closer(function() n = n + 1 end) end
    eq(n, 1)
    pcall(function() local _ <close> = ctx.closer(function() n = n + 1 end); error("x") end)
    eq(n, 2)
  end)

  test("main: kody wyjścia i czyste komunikaty", function()
    local function run_script(body)
      local f = fs.mktemp()
      fs.write(f, 'package.path, package.cpath = os.getenv("LUA_PATH"), os.getenv("LUA_CPATH")\nlocal L = require("legendaryos")\n' .. body)
      local r = proc.run({ "lua5.5", f, "arg1" }, { check = false, capture = true })
      fs.rm(f)
      return r
    end
    local r = run_script('L.main(function(args) io.write(args[1]) return 7 end)')
    eq(r.code, 7); eq(r.out, "arg1")
    r = run_script('L.main(function() L.run({"sh","-c","exit 9"}) end)')
    eq(r.code, 9); H.truthy(r.err:find("kod wyjścia 9"), r.err); H.truthy(not r.err:find("stack traceback"))
    r = run_script('L.main(function() L.scope(function(d) d(function() io.write("sprzątam") end); L.exit(4) end) end)')
    eq(r.code, 4); eq(r.out, "sprzątam")
    r = run_script('L.main(function() error("zwykły") end)')
    eq(r.code, 1); H.truthy(r.err:find("zwykły"))
    r = run_script('L.main(function() L.fs.read("/nie/ma") end)')
    eq(r.code, 1); H.truthy(r.err:find("No such file"))
  end)

  -- ------------------------------------------------------------ rozszerzenia 0.2: retry
  test("retry: ponawia do skutku, przekazuje numer próby i wyniki", function()
    local calls = 0
    local a, b = ctx.retry(function(n) calls = calls + 1; if n < 3 then error("zle " .. n, 0) end return "ok", n end, { delay = 0.001, tries = 5 })
    eq(a, "ok"); eq(b, 3); eq(calls, 3)
  end)

  test("retry: po ostatniej próbie rzuca ostatni błąd; backoff i on_retry", function()
    local waits, errs = {}, {}
    local e = H.raises(function()
      ctx.retry(function(n) error("próba " .. n, 0) end, {
        tries = 4, delay = 1, backoff = 3, max_delay = 5,
        sleep = function(s) waits[#waits + 1] = s end,
        on_retry = function(err, n, w) errs[#errs + 1] = n .. ":" .. tostring(err) end,
      })
    end)
    eq(e, "próba 4"); eq(waits, { 1, 3, 5 }); eq(errs, { "1:próba 1", "2:próba 2", "3:próba 3" })
  end)

  test("retry: retry_if, błędy exit i przerwanie snu nie są ponawiane, jitter", function()
    local calls = 0
    local e = H.raises(function()
      ctx.retry(function() calls = calls + 1; errors.throw("fatal", "nie ponawiaj") end,
        { tries = 5, delay = 0, retry_if = function(err) return err.kind ~= "fatal" end })
    end, "fatal")
    eq(calls, 1)
    calls = 0
    H.raises(function() ctx.retry(function() calls = calls + 1; errors.throw("exit", "koniec", { code = 3 }) end, { tries = 5, delay = 0 }) end, "exit")
    eq(calls, 1)
    calls = 0
    H.raises(function() ctx.retry(function() calls = calls + 1; error("x", 0) end, { tries = 5, sleep = function() return false end }) end)
    eq(calls, 1)
    local w = {}
    H.raises(function() ctx.retry(function() error("x", 0) end, { tries = 3, delay = 1, jitter = 0.5, sleep = function(s) w[#w + 1] = s end }) end)
    H.truthy(w[1] >= 0.5 and w[1] <= 1.5 and w[2] >= 1 and w[2] <= 3, "jitter: " .. w[1] .. ", " .. w[2])
    eq(ctx.retry(function() return 7 end), 7)
  end)

end
