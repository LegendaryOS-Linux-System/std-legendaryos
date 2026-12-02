local L = require("legendaryos")

for _, k in ipairs({ "fs", "path", "text", "json", "env", "proc", "sig", "cli", "log" }) do
  _G[k] = L[k]
end
-- moduły leniwe: dostępne w _G dopiero po pierwszym użyciu (__index na _G)
local LAZY = { "time", "re", "hash", "hex", "base64", "url", "toml", "yaml", "ini", "csv", "http", "sys" }
setmetatable(_G, {
  __index = function(_, k)
    for _, name in ipairs(LAZY) do
      if name == k then
        local m = L[k]
        rawset(_G, k, m)
        return m
      end
    end
  end,
})
for _, k in ipairs({ "run", "capture", "lines", "pipe", "shell", "which", "spawn", "try", "main", "with_dir", "with_env", "scope", "retry", "parallel" }) do
  _G[k] = L[k]
end
_G.sh = L.shell

return L
