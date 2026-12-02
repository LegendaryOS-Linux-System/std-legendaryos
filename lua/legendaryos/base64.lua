local errors = require("legendaryos.errors")

local M = {}

local STD = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local URL = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

local function alphabet(s)
  local t = {}
  for i = 1, 64 do
    t[i - 1] = s:sub(i, i)
  end
  return t
end
local ENC_STD, ENC_URL = alphabet(STD), alphabet(URL)

local DEC = {}
for i = 1, 64 do
  DEC[STD:byte(i)] = i - 1
  DEC[URL:byte(i)] = i - 1
end

--- encode(bajty, {url=false, pad=nil}) -> base64 (url=true: alfabet URL-safe i domyślnie bez paddingu)
function M.encode(s, opts)
  opts = opts or {}
  local enc = opts.url and ENC_URL or ENC_STD
  local pad = opts.pad
  if pad == nil then
    pad = not opts.url
  end
  local out = {}
  for i = 1, #s - 2, 3 do
    local a, b, c = s:byte(i, i + 2)
    local n = a << 16 | b << 8 | c
    out[#out + 1] = enc[n >> 18] .. enc[(n >> 12) & 63] .. enc[(n >> 6) & 63] .. enc[n & 63]
  end
  local rem = #s % 3
  if rem == 1 then
    local n = s:byte(-1) << 16
    out[#out + 1] = enc[n >> 18] .. enc[(n >> 12) & 63] .. (pad and "==" or "")
  elseif rem == 2 then
    local a, b = s:byte(-2, -1)
    local n = a << 16 | b << 8
    out[#out + 1] = enc[n >> 18] .. enc[(n >> 12) & 63] .. enc[(n >> 6) & 63] .. (pad and "=" or "")
  end
  return table.concat(out)
end

--- decode(napis) -> bajty. Akceptuje oba alfabety, białe znaki i brak paddingu.
function M.decode(s)
  local clean = s:gsub("%s", ""):gsub("=+$", "")
  if #clean % 4 == 1 then
    errors.throw("base64", "niepoprawna długość base64", { input = s })
  end
  local out = {}
  local n, bits = 0, 0
  for i = 1, #clean do
    local v = DEC[clean:byte(i)]
    if not v then
      errors.throw("base64", ("niepoprawny znak '%s' na pozycji %d"):format(clean:sub(i, i), i), { input = s })
    end
    n = (n << 6) | v
    bits = bits + 6
    if bits >= 8 then
      bits = bits - 8
      out[#out + 1] = string.char((n >> bits) & 0xff)
      n = n & ((1 << bits) - 1)
    end
  end
  return table.concat(out)
end

return M
