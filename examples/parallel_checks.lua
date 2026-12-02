#!/usr/bin/env lua5.5
-- Przykład: równoległe polecenia z limitem współbieżności, timeoutem i zbiorczym raportem.
--   ./examples/parallel_checks.lua
local L = require("legendaryos")
local time = L.time

L.main(function()
  local checks = {
    { cmd = { "sh", "-c", "sleep 0.4; echo lint ok" }, name = "lint" },
    { cmd = { "sh", "-c", "sleep 0.2; echo testy ok" }, name = "testy" },
    { cmd = { "sh", "-c", "sleep 30" }, name = "zawieszone", timeout = 1 },        -- zabite po 1 s (wraz z potomkami)
    { cmd = { "sh", "-c", "echo błąd >&2; exit 3" }, name = "budowa" },
  }
  local cmds = {}
  for i, c in ipairs(checks) do
    cmds[i] = { cmd = c.cmd, timeout = c.timeout }
  end

  local dt, results = time.measure(L.proc.parallel, cmds, { jobs = 3, check = false })
  for i, r in ipairs(results) do
    local status = r.timed_out and "TIMEOUT" or (r.ok and "ok" or ("kod " .. r.code))
    print(("%-12s %-8s %6s  %s"):format(checks[i].name, status, time.duration(r.duration), (r.out .. r.err):gsub("%s+$", "")))
  end
  print("razem: " .. time.duration(dt))

  -- to samo, ale z wyjątkiem przy pierwszej awarii (domyślne check = true)
  local ok, err = pcall(L.proc.parallel, { { "true" }, { "false" } })
  print(ok, err)
end)
