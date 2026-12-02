local core = require("legendaryos.core")
local errors = require("legendaryos.errors")

--- Skróty: md5, sha1, sha256, sha384, sha512 (liczone w Rust, bez wołania `sha256sum`).
-- Wynik domyślnie jako hex; `raw = true` zwraca surowe bajty.
local M = {}

M.algos = core.hash_algos

local BLOCK = { md5 = 64, sha1 = 64, sha256 = 64, sha384 = 128, sha512 = 128 }

local function must(v, msg, fields)
  if v == nil then
    errors.throw("hash", tostring(msg), type(fields) == "table" and fields or nil)
  end
  return v
end

function M.digest(algo, data, raw)
  return must(core.hash(algo, data, raw))
end

function M.file(algo, path, raw)
  local v, msg = core.hash_file(algo, path, raw)
  return must(v, ("hash %s: %s"):format(path, tostring(msg)), { path = path, algo = algo })
end

for _, a in ipairs(M.algos) do
  M[a] = function(data, raw)
    return M.digest(a, data, raw)
  end
end

local Hasher = {}
Hasher.__index = Hasher
function Hasher:update(data)
  self.h:update(data)
  return self
end
function Hasher:finish(raw)
  return self.h:finish(raw)
end

--- hasher(algo) -> obiekt z :update(dane) i :finish(raw)
function M.hasher(algo)
  return setmetatable({ h = must(core.hasher(algo)) }, Hasher)
end

--- hmac(algo, klucz, dane, raw) -> hex | bajty
function M.hmac(algo, key, data, raw)
  local block = BLOCK[algo] or errors.throw("hash", "hmac: nieznany algorytm: " .. tostring(algo))
  if #key > block then
    key = M.digest(algo, key, true)
  end
  key = key .. string.rep("\0", block - #key)
  local ipad, opad = {}, {}
  for i = 1, block do
    local b = key:byte(i)
    ipad[i] = string.char(b ~ 0x36)
    opad[i] = string.char(b ~ 0x5c)
  end
  local inner = M.digest(algo, table.concat(ipad) .. data, true)
  return M.digest(algo, table.concat(opad) .. inner, raw)
end

--- Porównanie w stałym czasie (hex bez rozróżniania wielkości liter).
function M.equal(a, b)
  a, b = a:lower(), b:lower()
  if #a ~= #b then
    return false
  end
  local diff = 0
  for i = 1, #a do
    diff = diff | (a:byte(i) ~ b:byte(i))
  end
  return diff == 0
end

--- verify(algo, sciezka, oczekiwany_hex) -> bool
function M.verify(algo, path, expected)
  return M.equal(M.file(algo, path), expected)
end

--- parse_sums(tekst) -> lista {hash=, name=} z pliku w formacie `sha256sum`.
function M.parse_sums(text)
  local out = {}
  for line in text:gmatch("[^\r\n]+") do
    local h, name = line:match("^(%x+)%s+%*?(.+)$")
    if h then
      out[#out + 1] = { hash = h:lower(), name = name }
    end
  end
  return out
end

return M
