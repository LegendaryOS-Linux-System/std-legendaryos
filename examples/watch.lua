#!/usr/bin/env lua5.5
-- Przykład: obserwuj katalog (inotify) i uruchom polecenie po serii zmian (debounce 0.3 s).
--   ./examples/watch.lua src -- make test
local L = require("legendaryos")

local app = {
  name = "watch", version = "0.1", help = "Uruchom polecenie po zmianach w katalogu",
  flags = {
    { name = "ext", type = "string", default = "", help = "tylko pliki z tym rozszerzeniem, np. lua" },
    { name = "once", help = "zakończ po pierwszym uruchomieniu" },
  },
  args = { { name = "dir" }, { name = "command", multiple = true } },
  run = function(p)
    local w = L.fs.watch(p.args.dir, { recursive = true, events = { "create", "modify", "delete", "move" } })
    L.log.info("obserwuję %s (Ctrl-C kończy)", p.args.dir)
    local pending = false
    while true do
      local ev = w:next(pending and 0.3 or nil)
      if ev then
        if p.flags.ext == "" or ev.path:match("%." .. p.flags.ext .. "$") then
          pending = true
          L.log.debug("zmiana: %s (%s)", ev.path, table.concat(ev.types, ","))
        end
      elseif pending then
        pending = false
        L.log.info("zmiany ustały — uruchamiam: %s", table.concat(p.args.command, " "))
        L.run(p.args.command, { check = false })
        if p.flags.once then break end
      else
        break -- przerwanie sygnałem
      end
    end
    w:close()
  end,
}

L.main(function(args)
  return L.cli.run(app, args)
end)
