local errors = require("legendaryos.errors")
local text = require("legendaryos.text")

local M = {}

local function usage_error(msg, prog)
  errors.throw("usage", msg, { prog = prog })
end

local function key(name)
  return (name:gsub("%-", "_"))
end

local function index_flags(list, inherited)
  local long, short = {}, {}
  for _, f in ipairs(inherited or {}) do
    long[f.name] = f
    if f.short then
      short[f.short] = f
    end
  end
  for _, f in ipairs(list or {}) do
    f.type = f.type or "boolean"
    long[f.name] = f
    if f.short then
      short[f.short] = f
    end
  end
  return long, short
end

local function convert(f, raw, prog)
  if f.type == "number" then
    local n = tonumber(raw)
    if not n then
      usage_error(("flaga --%s oczekuje liczby, dostała '%s'"):format(f.name, raw), prog)
    end
    return n
  elseif f.type == "boolean" then
    local l = tostring(raw):lower()
    if l == "true" or l == "1" or l == "yes" then
      return true
    elseif l == "false" or l == "0" or l == "no" then
      return false
    end
    usage_error(("flaga --%s oczekuje true/false, dostała '%s'"):format(f.name, raw), prog)
  end
  if f.choices then
    local okc = false
    for _, c in ipairs(f.choices) do
      okc = okc or c == raw
    end
    if not okc then
      usage_error(("flaga --%s: dozwolone wartości: %s"):format(f.name, table.concat(f.choices, ", ")), prog)
    end
  end
  return raw
end

local function set_flag(flags, f, v)
  if f.multiple then
    local k = key(f.name)
    flags[k] = flags[k] or {}
    table.insert(flags[k], v)
  else
    flags[key(f.name)] = v
  end
end

--- parse(spec, argv) -> { flags=, args=, command={...}, spec= }  (rzuca błąd "usage")
function M.parse(spec, argv, prog, inherited, base)
  prog = prog or spec.name or "program"
  local long, short = index_flags(spec.flags, inherited)
  local flags = base or {}
  for _, f in pairs(long) do
    if f.default ~= nil and flags[key(f.name)] == nil then
      flags[key(f.name)] = f.default
    end
  end
  local positional, only_pos = {}, false
  local i = 1
  local command_path = {}

  while i <= #argv do
    local a = argv[i]
    if only_pos then
      positional[#positional + 1] = a
    elseif a == "--" then
      only_pos = true
    elseif a == "--help" or a == "-h" then
      return { help = true, spec = spec, prog = prog, inherited = inherited, command = {} }
    elseif a == "--version" and spec.version then
      return { version = true, spec = spec, prog = prog, command = {} }
    elseif a:sub(1, 2) == "--" then
      local name, val = a:match("^%-%-([^=]+)=(.*)$")
      name = name or a:sub(3)
      local f, negate = long[name], false
      if not f and name:sub(1, 3) == "no-" and long[name:sub(4)] and long[name:sub(4)].type == "boolean" then
        f, negate = long[name:sub(4)], true
      end
      if not f then
        usage_error("nieznana flaga: --" .. name, prog)
      end
      if f.type == "boolean" then
        local v = true
        if val ~= nil then
          v = convert(f, val, prog)
        end
        set_flag(flags, f, v ~= negate)
      else
        if val == nil then
          i = i + 1
          val = argv[i]
          if val == nil then
            usage_error("flaga --" .. name .. " wymaga wartości", prog)
          end
        end
        set_flag(flags, f, convert(f, val, prog))
      end
    elseif a:sub(1, 1) == "-" and #a > 1 and not tonumber(a) then
      local k = 2
      while k <= #a do
        local c = a:sub(k, k)
        local f = short[c]
        if not f then
          usage_error("nieznana flaga: -" .. c, prog)
        end
        if f.type == "boolean" then
          set_flag(flags, f, true)
        else
          local rest = a:sub(k + 1):gsub("^=", "")
          if rest == "" then
            i = i + 1
            rest = argv[i]
            if rest == nil then
              usage_error("flaga -" .. c .. " wymaga wartości", prog)
            end
          end
          set_flag(flags, f, convert(f, rest, prog))
          break
        end
        k = k + 1
      end
    else
      local sub = spec.commands and #positional == 0 and spec.commands[a]
      if sub then
        local rest = { table.unpack(argv, i + 1) }
        local merged = {}
        for _, f in ipairs(inherited or {}) do
          merged[#merged + 1] = f
        end
        for _, f in ipairs(spec.flags or {}) do
          merged[#merged + 1] = f
        end
        local child = M.parse(sub, rest, prog .. " " .. a, merged, flags)
        table.insert(child.command, 1, a)
        return child
      elseif spec.commands and #positional == 0 and not spec.args then
        usage_error("nieznane polecenie: " .. a, prog)
      end
      positional[#positional + 1] = a
    end
    i = i + 1
  end

  -- wymagane flagi
  for _, f in pairs(long) do
    if f.required and flags[key(f.name)] == nil then
      usage_error("wymagana flaga: --" .. f.name, prog)
    end
  end

  -- argumenty pozycyjne
  local args, pi = {}, 1
  for n, a in ipairs(spec.args or {}) do
    if a.multiple then
      local rest = { table.unpack(positional, pi) }
      if #rest == 0 and not a.optional then
        usage_error("brakuje argumentu: " .. a.name, prog)
      end
      args[a.name] = rest
      pi = #positional + 1
    else
      local v = positional[pi]
      if v == nil and not a.optional then
        usage_error("brakuje argumentu: " .. a.name, prog)
      end
      args[a.name] = v
      pi = pi + 1
    end
    args[n] = args[a.name]
  end
  if pi <= #positional then
    if spec.args == nil and spec.commands == nil then
      for k, v in ipairs(positional) do
        args[k] = v
      end
    else
      usage_error("za dużo argumentów: " .. positional[pi], prog)
    end
  end
  if spec.commands and #positional == 0 and spec.run == nil then
    usage_error("wymagane polecenie: " .. table.concat(M.command_names(spec), ", "), prog)
  end

  return { flags = flags, args = args, command = {}, spec = spec, prog = prog }
end

function M.command_names(spec)
  local names = {}
  for n in pairs(spec.commands or {}) do
    names[#names + 1] = n
  end
  table.sort(names)
  return names
end

--- help(spec, prog) -> tekst pomocy
function M.help(spec, prog, inherited)
  prog = prog or spec.name or "program"
  local out = {}
  local usage = "Użycie: " .. prog
  if spec.commands then
    usage = usage .. " [opcje] <polecenie>"
  elseif #(spec.flags or {}) > 0 then
    usage = usage .. " [opcje]"
  end
  for _, a in ipairs(spec.args or {}) do
    local n = a.name .. (a.multiple and "..." or "")
    usage = usage .. (a.optional and (" [" .. n .. "]") or (" <" .. n .. ">"))
  end
  out[#out + 1] = usage
  if spec.help then
    out[#out + 1] = "\n" .. spec.help
  end
  if spec.commands then
    local rows = {}
    for _, n in ipairs(M.command_names(spec)) do
      rows[#rows + 1] = { "  " .. n, spec.commands[n].help or "" }
    end
    out[#out + 1] = "\nPolecenia:\n" .. text.table(rows)
  end
  local rows = {}
  local all = {}
  for _, f in ipairs(inherited or {}) do all[#all + 1] = f end
  for _, f in ipairs(spec.flags or {}) do all[#all + 1] = f end
  for _, f in ipairs(all) do
    local left = "  " .. (f.short and ("-" .. f.short .. ", ") or "    ") .. "--" .. f.name
    if f.type and f.type ~= "boolean" then
      left = left .. " <" .. f.type .. ">"
    end
    local right = f.help or ""
    if f.default ~= nil then
      right = right .. (right ~= "" and " " or "") .. "(domyślnie: " .. tostring(f.default) .. ")"
    end
    rows[#rows + 1] = { left, right }
  end
  rows[#rows + 1] = { "  -h, --help", "pokaż tę pomoc" }
  if spec.version then
    rows[#rows + 1] = { "      --version", "pokaż wersję" }
  end
  out[#out + 1] = "\nOpcje:\n" .. text.table(rows)
  return table.concat(out, "\n") .. "\n"
end

--- run(spec, argv) -> kod wyjścia. Parsuje, obsługuje --help/--version i woła spec.run(parsed).
-- Błędy użycia: komunikat na stderr, kod 2. Inne błędy są propagowane.
function M.run(spec, argv)
  argv = argv or arg or {}
  local ok, parsed = pcall(M.parse, spec, argv)
  if not ok then
    if errors.is(parsed, "usage") then
      io.stderr:write(parsed.prog or spec.name or "program", ": ", parsed.message, "\nSpróbuj: ", parsed.prog or spec.name or "program", " --help\n")
      return 2
    end
    error(parsed, 0)
  end
  if parsed.help then
    io.stdout:write(M.help(parsed.spec, parsed.prog, parsed.inherited))
    return 0
  end
  if parsed.version then
    io.stdout:write((parsed.spec.name or parsed.prog), " ", parsed.spec.version, "\n")
    return 0
  end
  local target = parsed.spec
  if not target.run then
    io.stderr:write(parsed.prog, ": brak polecenia\n")
    return 2
  end
  local r = target.run(parsed)
  return type(r) == "number" and r or 0
end

return M
