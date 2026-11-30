local core = require("legendaryos.core")
local errors = require("legendaryos.errors")

local M = {}

function M.get(name, default)
  local v = core.getenv(name)
  if v == nil then
    return default
  end
  return v
end

--- require(name): błąd, jeśli zmienna nie jest ustawiona.
function M.require(name)
  local v = core.getenv(name)
  if v == nil then
    errors.throw("env", "wymagana zmienna środowiskowa nie jest ustawiona: " .. name, { name = name })
  end
  return v
end

function M.has(name)
  return core.getenv(name) ~= nil
end

function M.set(name, value)
  local ok, msg = core.setenv(name, tostring(value))
  if not ok then
    errors.throw("env", "env.set " .. tostring(name) .. ": " .. msg, { name = name })
  end
  return value
end

function M.unset(name)
  local ok, msg = core.unsetenv(name)
  if not ok then
    errors.throw("env", "env.unset " .. tostring(name) .. ": " .. msg, { name = name })
  end
end

function M.all()
  return core.environ()
end

--- Lista katalogów z $PATH (lub innej zmiennej rozdzielanej ':').
function M.path(var)
  local out = {}
  for dir in (M.get(var or "PATH", "")):gmatch("[^:]+") do
    out[#out + 1] = dir
  end
  return out
end

function M.prepend_path(dir, var)
  var = var or "PATH"
  local cur = M.get(var)
  M.set(var, cur and cur ~= "" and (dir .. ":" .. cur) or dir)
end

function M.append_path(dir, var)
  var = var or "PATH"
  local cur = M.get(var)
  M.set(var, cur and cur ~= "" and (cur .. ":" .. dir) or dir)
end

--- Proxy: env.vars.HOME, env.vars.EDITOR = "nvim", env.vars.X = nil (unset).
M.vars = setmetatable({}, {
  __index = function(_, k)
    return core.getenv(k)
  end,
  __newindex = function(_, k, v)
    if v == nil then
      M.unset(k)
    else
      M.set(k, v)
    end
  end,
  __pairs = function()
    return next, core.environ(), nil
  end,
})

return M
