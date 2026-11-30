local core = require("legendaryos.core")

local M = {}
local LEVELS = { debug = 1, info = 2, warn = 3, error = 4, silent = 5 }
local COLORS = { debug = "2", info = "32", warn = "33", error = "31" }
local current = LEVELS[core.getenv("LEGENDARY_LOG") or "info"] or LEVELS.info

local use_color = core.isatty(2) and core.getenv("NO_COLOR") == nil

function M.level(name)
  assert(LEVELS[name], "log.level: nieznany poziom " .. tostring(name))
  current = LEVELS[name]
end

local function emit(level, fmt, ...)
  if LEVELS[level] < current then
    return
  end
  local msg = select("#", ...) > 0 and string.format(fmt, ...) or tostring(fmt)
  local tag = level:upper()
  if use_color then
    tag = "\27[" .. COLORS[level] .. "m" .. tag .. "\27[0m"
  end
  io.stderr:write(tag, " ", msg, "\n")
end

for level in pairs(COLORS) do
  M[level] = function(...)
    emit(level, ...)
  end
end

return M
