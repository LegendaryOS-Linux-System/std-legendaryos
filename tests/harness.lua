local H = { passed = 0, failed = 0, current = "" }

local function show(v)
  if type(v) == "table" then
    local parts = {}
    for k, x in pairs(v) do parts[#parts + 1] = tostring(k) .. "=" .. show(x) end
    table.sort(parts)
    return "{" .. table.concat(parts, ", ") .. "}"
  end
  return type(v) == "string" and string.format("%q", v) or tostring(v)
end

local function deep_eq(a, b)
  if type(a) ~= type(b) then return false end
  if type(a) ~= "table" then return a == b end
  for k, v in pairs(a) do if not deep_eq(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

function H.eq(got, want, msg)
  if not deep_eq(got, want) then
    error(string.format("%s\n   oczekiwano: %s\n   otrzymano:  %s", msg or "nierówne", show(want), show(got)), 2)
  end
end

function H.truthy(v, msg) if not v then error(msg or "oczekiwano prawdy", 2) end end

--- raises(fn, kind?, pattern?) -> błąd
function H.raises(fn, kind, pattern)
  local E = require("legendaryos.errors")
  local ok, err = pcall(fn)
  if ok then error("oczekiwano błędu, a go nie było", 2) end
  if kind and not E.is(err, kind) then error("zły rodzaj błędu: " .. tostring(err), 2) end
  if pattern and not tostring(err):find(pattern) then
    error(("komunikat '%s' nie pasuje do '%s'"):format(tostring(err), pattern), 2)
  end
  return err
end

function H.test(name, fn)
  H.current = name
  local ok, err = xpcall(fn, function(e) return tostring(e) end)
  if ok then
    H.passed = H.passed + 1
    io.write("  ok   ", name, "\n")
  else
    H.failed = H.failed + 1
    io.write("  FAIL ", name, "\n       ", tostring(err):gsub("\n", "\n       "), "\n")
  end
end

function H.finish()
  io.write(string.format("\n%d ok, %d nie powiodło się\n", H.passed, H.failed))
  os.exit(H.failed == 0 and 0 or 1)
end

return H
