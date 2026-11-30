#!/usr/bin/env lua5.5
-- Odpowiednik typowego skryptu Basha:
--   set -e; tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
--   git ls-files '*.lua' | xargs wc -l | sort -n | tail -3
local L = require("legendaryos")

L.main(function()
  L.fs.with_tempdir(function(tmp)                      -- mktemp -d + trap EXIT
    local out = L.capture({                            -- potok bez /bin/sh
      { "find", ".", "-name", "*.lua", "-not", "-path", "./tests/*" },
      { "xargs", "wc", "-l" },
      { "sort", "-n" },
      { "tail", "-n", "3" },
    })
    L.fs.write(tmp .. "/raport.txt", out .. "\n")
    print(L.fs.read(tmp .. "/raport.txt"))

    -- JSON bez jq:
    local data = L.json.decode('{"nazwa":"std-legendaryos","tagi":["lua","rust"]}')
    print(data.nazwa, table.concat(data.tagi, ","))
  end)
end)
