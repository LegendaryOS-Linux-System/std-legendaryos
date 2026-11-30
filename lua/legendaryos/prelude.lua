local L = require("legendaryos")

for _, k in ipairs({ "fs", "path", "text", "json", "env", "proc", "sig", "cli", "log" }) do
  _G[k] = L[k]
end
for _, k in ipairs({ "run", "capture", "lines", "pipe", "shell", "which", "spawn", "try", "main", "with_dir", "with_env", "scope" }) do
  _G[k] = L[k]
end
_G.sh = L.shell

return L
