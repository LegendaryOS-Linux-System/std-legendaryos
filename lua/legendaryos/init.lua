local M = { _VERSION = "0.2.0" }

M.core = require("legendaryos.core")
for _, name in ipairs({ "errors", "path", "text", "json", "fs", "env", "proc", "sig", "ctx", "cli", "log" }) do
  M[name] = require("legendaryos." .. name)
end

-- Moduły ładowane leniwie (przy pierwszym użyciu), żeby start skryptu był szybki.
local LAZY = {
  time = true, re = true, hash = true, hex = true, base64 = true, url = true, toml = true, yaml = true,
  ini = true, csv = true, http = true, sys = true, pool = true,
}
setmetatable(M, {
  __index = function(t, k)
    if LAZY[k] then
      local m = require("legendaryos." .. k)
      rawset(t, k, m)
      return m
    end
  end,
})

-- Skróty do najczęstszych funkcji
M.run, M.capture, M.lines, M.pipe = M.proc.run, M.proc.capture, M.proc.lines, M.proc.pipe
M.shell, M.which, M.spawn = M.proc.shell, M.proc.which, M.proc.spawn
M.try, M.throw, M.finally = M.errors.try, M.errors.throw, M.errors.finally
M.main, M.exit, M.scope = M.ctx.main, M.ctx.exit, M.ctx.scope
M.with_dir, M.with_env, M.closer = M.ctx.with_dir, M.ctx.with_env, M.ctx.closer
M.retry = M.ctx.retry
M.parallel = function(...)
  return M.proc.parallel(...)
end

return M
