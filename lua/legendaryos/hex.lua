local errors = require("legendaryos.errors")

local M = {}

--- encode(bajty, {upper=false, sep=nil}) -> "deadbeef" (sep np. ":" => "de:ad:be:ef")
function M.encode(s, opts)
  opts = opts or {}
  local fmt = opts.upper and "%02X" or "%02x"
  local out = {}
  for i = 1, #s do
    out[i] = fmt:format(s:byte(i))
  end
  return table.concat(out, opts.sep or "")
end

--- decode("de:ad be-ef") -> bajty (dozwolone separatory: spacja : - )
function M.decode(h)
  local clean = h:gsub("[%s:%-]", "")
  if #clean % 2 ~= 0 or clean:find("%X") then
    errors.throw("hex", "niepoprawny napis szesnastkowy", { input = h })
  end
  return (clean:gsub("%x%x", function(x)
    return string.char(tonumber(x, 16))
  end))
end

return M
