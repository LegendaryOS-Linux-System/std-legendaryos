#!/usr/bin/env lua5.5
-- Przykład: pytania, wybór z listy, pasek postępu i uzupełnianie dla powłoki.
--   ./examples/interactive.lua
--   ./examples/interactive.lua --completion bash > /tmp/c.bash && . /tmp/c.bash
local L = require("legendaryos")
local cli = L.cli

local app = {
  name = "interactive", version = "0.1", help = "Demo interakcji",
  flags = { { name = "yes", short = "y", help = "nie pytaj o potwierdzenie" } },
  run = function(p)
    local name = cli.input("Nazwa projektu", { default = "demo", validate = function(v) return v:match("^[%w_%-]+$") ~= nil, "tylko litery, cyfry, - i _" end })
    local kind = cli.select("Typ projektu", { "biblioteka", "aplikacja", { label = "skrypt", value = "script" } }, { default = 2 })
    if not (p.flags.yes or cli.confirm(("Utworzyć %s '%s'?"):format(kind, name), { default = true })) then
      return 1
    end
    local bar = cli.progress({ total = 20, label = "tworzenie" })
    for _ = 1, 20 do
      L.time.sleep(0.03)
      bar:inc()
    end
    bar:finish("gotowe: " .. name)
  end,
}

L.main(function(args)
  return cli.run(app, args)
end)
