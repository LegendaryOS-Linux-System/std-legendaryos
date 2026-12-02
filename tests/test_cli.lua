return function(H)
  local cli = require("legendaryos.cli")
  local test, eq = H.test, H.eq

  local spec = {
    name = "tool", version = "1.2", help = "Narzędzie testowe",
    flags = {
      { name = "force", short = "f", help = "wymuś" },
      { name = "verbose", short = "v" },
      { name = "jobs", short = "j", type = "number", default = 4 },
      { name = "out", short = "o", type = "string" },
      { name = "tag", type = "string", multiple = true },
      { name = "dry-run", type = "boolean" },
      { name = "mode", type = "string", choices = { "a", "b" } },
    },
    args = { { name = "src" }, { name = "rest", optional = true, multiple = true } },
  }
  local function parse(...) return cli.parse(spec, { ... }) end

  test("flagi długie i krótkie", function()
    local p = parse("--force", "-j", "8", "--out=x.txt", "a")
    eq(p.flags.force, true); eq(p.flags.jobs, 8); eq(p.flags.out, "x.txt"); eq(p.args.src, "a")
    eq(parse("a").flags.jobs, 4, "wartość domyślna")
    eq(parse("-fv", "a").flags.verbose, true)
    eq(parse("-j4", "a").flags.jobs, 4)
    eq(parse("-o=y", "a").flags.out, "y")
    eq(parse("--dry-run", "a").flags.dry_run, true)
    eq(parse("--no-dry-run", "a").flags.dry_run, false)
    eq(parse("--force=false", "a").flags.force, false)
  end)

  test("multiple i pozycyjne", function()
    local p = parse("--tag", "x", "--tag=y", "src", "r1", "r2")
    eq(p.flags.tag, { "x", "y" }); eq(p.args.rest, { "r1", "r2" }); eq(p.args[1], "src")
    eq(parse("src").args.rest, {})
  end)

  test("-- kończy flagi, liczby ujemne to argumenty", function()
    eq(parse("--", "--force").args.src, "--force")
    eq(parse("-5").args.src, "-5")
  end)

  test("błędy użycia", function()
    H.raises(function() parse() end, "usage", "brakuje argumentu: src")
    H.raises(function() parse("--nie", "a") end, "usage", "nieznana flaga")
    H.raises(function() parse("-z", "a") end, "usage", "nieznana flaga")
    H.raises(function() parse("--jobs", "abc", "a") end, "usage", "liczby")
    H.raises(function() parse("--out") end, "usage", "wymaga wartości")
    H.raises(function() parse("--mode", "c", "a") end, "usage", "dozwolone")
    H.raises(function() cli.parse({ args = { { name = "x" } } }, { "1", "2" }) end, "usage", "za dużo")
    H.raises(function() cli.parse({ flags = { { name = "r", type = "string", required = true } } }, {}) end, "usage", "wymagana flaga")
  end)

  local app = {
    name = "git2", version = "9",
    flags = { { name = "quiet", short = "q" } },
    commands = {
      add = { help = "dodaj", flags = { { name = "all", short = "A" } }, args = { { name = "path", multiple = true } },
              run = function(p) _G.CALLED = { cmd = p.command, all = p.flags.all, quiet = p.flags.quiet, paths = p.args.path } end },
      status = { help = "status", run = function() _G.CALLED = "status"; return 3 end },
    },
  }

  test("podkomendy dziedziczą flagi rodzica", function()
    eq(cli.run(app, { "-q", "add", "-A", "x", "y" }), 0)
    eq(_G.CALLED, { cmd = { "add" }, all = true, quiet = true, paths = { "x", "y" } })
    eq(cli.run(app, { "add", "-q", "f" }), 0); eq(_G.CALLED.quiet, true)
    eq(cli.run(app, { "status" }), 3, "kod wyjścia z run")
  end)

  test("help, version, błędy w run()", function()
    local out = {}
    local real = io.stdout
    local buf = {}
    io.stdout = { write = function(self, ...) for _, s in ipairs({ ... }) do buf[#buf + 1] = s end return self end }
    local c1 = cli.run(app, { "--help" }); local c2 = cli.run(app, { "add", "--help" }); local c3 = cli.run(app, { "--version" })
    io.stdout = real
    local all = table.concat(buf)
    eq(c1, 0); eq(c2, 0); eq(c3, 0)
    H.truthy(all:find("Polecenia:"), all); H.truthy(all:find("add%s+dodaj")); H.truthy(all:find("git2 add"))
    H.truthy(all:find("%-A, %-%-all")); H.truthy(all:find("%-q, %-%-quiet")); H.truthy(all:find("git2 9"))
    eq(cli.run(app, { "nieznane" }), 2)
    eq(cli.run(app, {}), 2)
  end)

  test("help dla pojedynczej komendy zawiera typy i domyślne", function()
    local h = cli.help(spec, "tool")
    H.truthy(h:find("Użycie: tool %[opcje%] <src> %[rest%.%.%.%]"), h)
    H.truthy(h:find("%-%-jobs <number>")); H.truthy(h:find("domyślnie: 4"))
  end)

  -- ------------------------------------------------------------ rozszerzenia 0.2: prompty, postęp, uzupełnianie
  local function fake_io(lines)
    local i, out = 0, {}
    local io_ = {
      input = { read = function() i = i + 1; return lines[i] end },
      output = { write = function(_, ...) out[#out + 1] = table.concat({ ... }) end, flush = function() end },
    }
    return io_, out
  end

  test("confirm: tak/nie, domyślne, ponowne pytanie, EOF", function()
    local saved = cli.io
    local function ask(lines, opts) cli.io = fake_io(lines); return cli.confirm("Czy?", opts) end
    eq(ask({ "t" }), true); eq(ask({ "TAK" }), true); eq(ask({ "y" }), true); eq(ask({ "n" }), false); eq(ask({ "nie" }), false)
    eq(ask({ "" }), false); eq(ask({ "" }, { default = true }), true); eq(ask({}, { default = true }), true); eq(ask({}), false)
    eq(ask({ "może", "tak" }), true)
    local io_, out = fake_io({ "x", "n" }); cli.io = io_; cli.confirm("Czy?")
    H.truthy(out[1]:find("[t/N]", 1, true) and out[2]:find("Odpowiedz", 1, true), table.concat(out))
    cli.io = saved
  end)

  test("input: domyślna wartość, wymagane, walidacja, EOF", function()
    local saved = cli.io
    local function ask(lines, opts) local io_, out = fake_io(lines); cli.io = io_; return cli.input("Port", opts), out end
    eq(ask({ "8080" }), "8080"); eq(ask({ "" }, { default = "80" }), "80"); eq(ask({}, { default = "80" }), "80")
    eq(ask({ "", "x" }, { required = true }), "x")
    local v, out = ask({ "abc", "12" }, { validate = function(s) return tonumber(s) ~= nil, "to nie liczba" end })
    eq(v, "12"); H.truthy(table.concat(out):find("to nie liczba", 1, true), "komunikat walidacji")
    H.raises(function() ask({}) end, "input")
    cli.io = saved
  end)

  test("select: numer, prefiks, wartości, domyślny, EOF", function()
    local saved = cli.io
    local function pick(lines, items, opts) local io_, out = fake_io(lines); cli.io = io_; return table.pack(cli.select("Wybierz", items or { "alfa", "beta", "gamma" }, opts)), out end
    eq(pick({ "2" })[1], "beta"); eq(pick({ "2" })[2], 2); eq(pick({ "ga" })[1], "gamma"); eq(pick({ "9", "0", "be" })[2], 2)
    eq(pick({ "", }, nil, { default = 3 })[1], "gamma"); eq(pick({}, nil, { default = 1 })[1], "alfa")
    eq(pick({ "2" }, { { label = "Pierwszy", value = 10 }, { label = "Drugi", value = 20 } })[1], 20)
    local _, out = pick({ "1" }, nil, { default = 1 })
    H.truthy(table.concat(out):find("1) alfa  (domyślnie)", 1, true), table.concat(out))
    local amb = pick({ "a", "alfa" }, { "alfa", "alba" }); eq(amb[1], "alfa")
    H.raises(function() pick({}) end, "input")
    cli.io = saved
  end)

  test("progress: render, tryb nie-tty, finish idempotentny", function()
    local buf = {}
    local stream = { write = function(_, ...) buf[#buf + 1] = table.concat({ ... }) end, flush = function() end }
    local p = cli.progress({ total = 10, tty = false, stream = stream, label = "pobieranie", width = 10 })
    p:inc(5); p:update(10)
    eq(#buf, 0)
    p:finish(); p:finish()
    eq(buf, { "pobieranie [##########] 100% 10/10\n" })
    buf = {}
    local t = cli.progress({ total = 4, tty = true, stream = stream, width = 4 })
    t:update(2)
    H.truthy(buf[1]:find("\r[##--]  50% 2/4", 1, true), buf[1])
    t:finish("gotowe"); H.truthy(buf[#buf]:find("gotowe", 1, true) and buf[#buf]:find("\n", 1, true), "finish")
    local s = cli.progress({ tty = false, stream = stream }); s:inc(3)
    buf = {}; s:finish(); H.truthy(buf[1]:match("^[|/%-\\] 3\n$") or buf[1]:match("%d"), buf[1])
    do local c <close> = cli.progress({ total = 1, tty = false, stream = stream }) end
  end)

  local spec = {
    name = "app", version = "1.0",
    flags = { { name = "verbose", short = "v", help = "gadatliwy" }, { name = "fmt", type = "string", choices = { "json", "yaml" }, help = "format" } },
    commands = {
      build = { help = "buduj", flags = { { name = "jobs", short = "j", type = "number" } }, run = function() end },
      test = { help = "testuj", run = function() end, commands = { unit = { help = "jednostkowe", run = function() end } } },
    },
  }

  test("completion: bash zawiera polecenia, flagi i wartości", function()
    local s = cli.completion(spec, "bash")
    for _, frag in ipairs({ "_app_complete", "complete -o filenames -F _app_complete app", "'build test'", "'unit'", "--verbose", "--jobs", "'json yaml'" }) do
      H.truthy(s:find(frag, 1, true), "brak: " .. frag)
    end
    local proc = require("legendaryos.proc")
    local fs = require("legendaryos.fs")
    if proc.which("bash") then
      fs.with_tempdir(function(d)
        fs.write(d .. "/c.bash", s)
        local function complete(words, cword)
          local script = ("source %s; COMP_WORDS=(%s); COMP_CWORD=%d; _app_complete; echo \"${COMPREPLY[*]}\""):format(d .. "/c.bash", words, cword)
          return proc.capture({ "bash", "-c", script }):gsub("%s+$", "")
        end
        eq(complete("app ''", 1), "build test"); eq(complete("app test ''", 2), "unit"); eq(complete("app --fmt ''", 2), "json yaml")
        eq(complete("app bu", 1), "build"); eq(complete("app build --j", 2), "--jobs")
      end)
    end
  end)

  test("completion: zsh i fish, nieznana powłoka", function()
    local z = cli.completion(spec, "zsh")
    H.truthy(z:find("#compdef app", 1, true) and z:find("_describe", 1, true) and z:find("'build:buduj'", 1, true), "zsh")
    H.truthy(z:find("_app_test_unit", 1, true) and z:find("--fmt=[format]:string:(json yaml)", 1, true), "zsh zagnieżdżone")
    local f = cli.completion(spec, "fish")
    H.truthy(f:find("complete -c app -f", 1, true) and f:find("-a 'build'", 1, true) and f:find("-l fmt", 1, true), "fish")
    local e = H.raises(function() cli.completion(spec, "csh") end, "usage"); H.truthy(e.message:find("bash, zsh, fish", 1, true), e.message)
  end)

  test("run: --completion wypisuje skrypt, można wyłączyć, help wspomina o fladze", function()
    local old = io.stdout
    local buf = {}
    io.stdout = { write = function(_, ...) buf[#buf + 1] = table.concat({ ... }) end }
    local ok, code = pcall(cli.run, spec, { "--completion", "bash" })
    io.stdout = old
    eq(ok, true); eq(code, 0); H.truthy(table.concat(buf):find("_app_complete", 1, true), "skrypt")
    buf = {}; io.stdout = { write = function(_, ...) buf[#buf + 1] = table.concat({ ... }) end }
    pcall(cli.run, spec, { "--completion=zsh" }); io.stdout = old
    H.truthy(table.concat(buf):find("#compdef", 1, true), "zsh przez =")
    local off = {}; for k, v in pairs(spec) do off[k] = v end; off.completion = false
    local err = {}
    local olderr = io.stderr
    io.stderr = { write = function(_, ...) err[#err + 1] = table.concat({ ... }) end }
    local ok2, code2 = pcall(cli.run, off, { "--completion", "bash" }); io.stderr = olderr
    eq(ok2, true); H.truthy(code2 ~= 0, "wyłączone: traktowane jak nieznana flaga")
    H.truthy(cli.help(spec, "app"):find("--completion", 1, true), "help")
  end)

end
