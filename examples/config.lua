#!/usr/bin/env lua5.5
-- Przykład: ten sam plik konfiguracyjny w TOML / YAML / INI / JSON + CSV, scalony z $ENV.
--   ./examples/config.lua
local L = require("legendaryos")
local toml, yaml, ini, csv, json = L.toml, L.yaml, L.ini, L.csv, L.json

L.main(function()
  L.fs.with_tempdir(function(d)
    L.fs.write(d .. "/app.toml", [[
name = "demo"
port = 8080
tags = ["a", "b"]
[db]
host = "localhost"
pool = 5
]])
    local cfg = toml.load(d .. "/app.toml")
    print("TOML  ->", json.encode(cfg))

    yaml.save(d .. "/app.yaml", cfg)
    print("YAML:\n" .. L.text.indent(L.fs.read(d .. "/app.yaml"), "  "))
    assert(json.encode(yaml.load(d .. "/app.yaml")) == json.encode(cfg))

    ini.save(d .. "/app.ini", { name = "demo", db = cfg.db })
    print("INI   ->", json.encode(ini.load(d .. "/app.ini")))

    -- nadpisanie z zmiennych środowiskowych: APP_PORT=9000 ./examples/config.lua
    local port = tonumber(L.env.get("APP_PORT")) or cfg.port
    print("port  ->", port)

    csv.save(d .. "/hosts.csv", { { host = "a", cpu = 4 }, { host = "b,1", cpu = 8 } })
    for _, r in ipairs(csv.load(d .. "/hosts.csv", { header = true, types = true })) do
      print(("host=%s cpu=%d"):format(r.host, r.cpu))
    end
  end)
end)
