return function(H)
  local proc = require("legendaryos.proc")
  local fs = require("legendaryos.fs")
  local test, eq = H.test, H.eq

  test("capture + trim", function()
    eq(proc.capture({ "printf", "a\nb\n\n" }), "a\nb")
    eq(proc.capture("echo   'a  b'  c"), "a  b c")
  end)

  test("argumenty ze spacjami i znakami specjalnymi nie przechodzą przez shell", function()
    local nasty = "a b; $(rm -rf /) `x` *.lua 'q' \"d\""
    eq(proc.capture({ "printf", "%s", nasty }), nasty)
    eq(proc.capture({ "echo", 42 }), "42")
  end)

  test("kod wyjścia / check", function()
    local r = proc.run({ "sh", "-c", "echo out; echo err >&2; exit 3" }, { check = false, capture = true })
    eq(r.ok, false); eq(r.code, 3); eq(r.out, "out\n"); eq(r.err, "err\n")
    local e = H.raises(function() proc.run({ "sh", "-c", "echo zle >&2; exit 4" }, { capture = true }) end, "proc", "kod wyjścia 4")
    eq(e.code, 4); H.truthy(e.message:find("zle"), "stderr w komunikacie")
    H.truthy(proc.run({ "true" }).ok)
  end)

  test("zabity sygnałem", function()
    local r = proc.run({ "sh", "-c", "kill -9 $$" }, { check = false })
    eq(r.signal, 9); eq(r.code, 137)
  end)

  test("brak polecenia => błąd spawn", function()
    local e = H.raises(function() proc.run({ "nie-ma-takiego-polecenia-xyz" }) end, "spawn", "No such file")
    eq(e.errno, 2)
    H.raises(function() proc.run({}) end, "proc")
    H.raises(function() proc.run({ "echo", {} }) end, "proc")
  end)

  test("input -> stdin, w tym duże dane bez zakleszczenia", function()
    eq(proc.capture({ "cat" }, { input = "dane" }), "dane")
    local big = string.rep("0123456789", 300000) -- 3 MB
    eq(#proc.capture({ "cat" }, { input = big }), #big)
  end)

  test("potok + pipefail", function()
    eq(proc.capture({ { "printf", "b\na\nc\n" }, { "sort" }, { "head", "-n", "2" } }), "a\nb")
    local r = proc.run({ { "sh", "-c", "exit 5" }, { "cat" } }, { check = false })
    eq(r.ok, false); eq(r.code, 5)
    H.truthy(proc.run({ { "sh", "-c", "exit 5" }, { "cat" } }, { check = false, pipefail = false }).ok)
    H.raises(function() proc.run({ { "true" }, { "nie-ma-xyz" } }) end, "spawn")
  end)

  test("stderr: null / stdout (2>&1)", function()
    eq(proc.capture({ "sh", "-c", "echo e >&2" }, { stderr = "null" }), "")
    eq(proc.capture({ "sh", "-c", "echo o; echo e >&2" }, { stderr = "stdout" }), "o\ne")
    eq(proc.run({ "sh", "-c", "echo o; echo e >&2" }, { quiet = true }).out, nil)
  end)

  test("env i cwd", function()
    eq(proc.capture({ "sh", "-c", "echo $FOO-$BAR" }, { env = { FOO = "1", BAR = 2 } }), "1-2")
    eq(proc.capture({ "sh", "-c", "echo ${HOME-brak}" }, { env = { HOME = false } }), "brak")
    eq(proc.capture({ "env" }, { clean_env = true, env = { X = "1" } }), "X=1")
    eq(proc.capture({ "pwd" }, { cwd = "/tmp" }), "/tmp")
    H.raises(function() proc.run({ "true" }, { cwd = "/nie/ma" }) end, "spawn")
  end)

  test("lines / json / Result", function()
    eq(proc.lines({ "printf", "a\nb\n" }), { "a", "b" })
    eq(proc.json({ "echo", '{"k":[1,2]}' }).k, { 1, 2 })
    eq(tostring(proc.run({ "echo", "x" }, { capture = true })), "x\n")
  end)

  test("shell jako wyjście awaryjne i quote", function()
    eq(proc.capture({ "/bin/sh", "-c", "echo $((1+2)) | tr 3 x" }), "x")
    eq(proc.shell("echo a | wc -c", { capture = "stdout" }).out:match("%d+"), "2")
    eq(proc.quote("it's"), "'it'\\''s'"); eq(proc.quote("ok-1.txt"), "ok-1.txt"); eq(proc.quote(""), "''")
    eq(proc.split([[a "b c" 'd e' f\ g "q\"x"]]), { "a", "b c", "d e", "f g", 'q"x' })
    H.raises(function() proc.split("a 'b") end, "proc")
  end)

  test("which", function()
    H.truthy(proc.which("sh")); eq(proc.which("nie-ma-xyz"), nil); eq(proc.which("/bin/sh"), "/bin/sh")
    eq(proc.which("/etc/passwd"), nil, "plik bez x")
  end)

  test("spawn: odczyt, zapis, wait, kill, lines", function()
    local p = proc.spawn({ "cat" }, { stdin = "pipe", stdout = "pipe" })
    p:write("jeden\ndwa\n"):close_stdin()
    local got = {}
    for l in p:lines() do got[#got + 1] = l end
    eq(got, { "jeden", "dwa" }); eq(p:wait(), 0)

    local s = proc.spawn({ "sleep", "30" })
    eq(s:try_wait(), false)
    s:kill("TERM")
    local code, sig = s:wait({ check = false })
    eq(sig, 15); eq(code, 143)

    local f = proc.spawn({ "sh", "-c", "exit 2" })
    H.raises(function() f:wait() end, "proc", "kod wyjścia 2")

    local e = proc.spawn({ "sh", "-c", "echo oo; echo ee >&2" }, { stdout = "pipe", stderr = "pipe" })
    eq(e:read_all(), "oo\n"); eq(e:read_err_all(), "ee\n"); e:wait()
  end)

  test("zapis do zamkniętego potoku nie zabija skryptu (SIGPIPE)", function()
    local p = proc.spawn({ "true" }, { stdin = "pipe" })
    p:wait()
    H.raises(function() p:write(string.rep("x", 100000)); p:write("y") end, "proc")
    local r = proc.run({ "true" }, { input = string.rep("x", 5000000) })
    H.truthy(r.ok)
  end)

  test("exec zastępuje proces", function()
    local out = proc.capture({ "lua5.5", "-e", [[
      package.path, package.cpath = os.getenv("LUA_PATH"), os.getenv("LUA_CPATH")
      io.write("przed ") require("legendaryos").proc.exec({"echo", "po"})
      io.write("NIE DOCHODZI")]] })
    eq(out, "przed po")
  end)
end
