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
end
