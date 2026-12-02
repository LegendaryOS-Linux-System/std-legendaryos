local errors = require("legendaryos.errors")
local text = require("legendaryos.text")
local core = require("legendaryos.core")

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
  if inherited == nil and spec.completion ~= false then
    rows[#rows + 1] = { "      --completion <sh>", "wypisz skrypt uzupełniania (bash, zsh, fish)" }
  end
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
  if spec.completion ~= false and argv[1] and argv[1]:match("^%-%-completion") then
    local shell = argv[1]:match("^%-%-completion=(.+)$") or argv[2]
    if shell then
      local ok, script = pcall(M.completion, spec, shell)
      if not ok then
        io.stderr:write((spec.name or "program"), ": ", tostring(script), "\n")
        return 2
      end
      io.stdout:write(script)
      return 0
    end
  end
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

-- ---------------------------------------------------------------- interakcja z użytkownikiem

--- Strumienie używane przez confirm/input/select/password (do testów można podmienić).
-- Pytania idą na stderr, żeby stdout zostało czyste dla potoków.
M.io = { input = io.stdin, output = io.stderr }

local function ask(prompt)
  M.io.output:write(prompt)
  M.io.output:flush()
  return M.io.input:read("l")
end

--- confirm(pytanie, {default=false}) -> bool. Akceptuje t/tak/y/yes oraz n/nie/no; EOF lub pusta linia = default.
function M.confirm(question, opts)
  opts = opts or {}
  local def = opts.default == true
  local hint = def and "[T/n]" or "[t/N]"
  while true do
    local line = ask(("%s %s "):format(question, hint))
    if line == nil then
      return def
    end
    line = line:lower():match("^%s*(.-)%s*$")
    if line == "" then
      return def
    elseif line == "y" or line == "yes" or line == "t" or line == "tak" then
      return true
    elseif line == "n" or line == "no" or line == "nie" then
      return false
    end
    M.io.output:write("Odpowiedz t (tak) albo n (nie).\n")
  end
end

--- input(pytanie, {default=nil, required=false, validate=fn(v) -> true | false, "powód"}) -> napis
-- EOF bez default: błąd "input".
function M.input(question, opts)
  opts = opts or {}
  local suffix = opts.default ~= nil and (" [" .. tostring(opts.default) .. "]") or ""
  while true do
    local line = ask(question .. suffix .. ": ")
    if line == nil then
      if opts.default ~= nil then
        return opts.default
      end
      errors.throw("input", "brak danych wejściowych (EOF) dla pytania: " .. question)
    end
    if line == "" and opts.default ~= nil then
      line = tostring(opts.default)
    end
    if line == "" and opts.required then
      M.io.output:write("Ta wartość jest wymagana.\n")
    else
      local ok, why = true, nil
      if opts.validate then
        ok, why = opts.validate(line)
      end
      if ok ~= false then
        return line
      end
      M.io.output:write((why or "Niepoprawna wartość.") .. "\n")
    end
  end
end

--- password(pytanie) -> napis (bez echa, gdy stdin to terminal)
function M.password(question)
  local tty = M.io.input == io.stdin and core.isatty(0)
  local proc = require("legendaryos.proc")
  if tty then
    proc.run({ "stty", "-echo" }, { quiet = true, check = false })
  end
  local ok, line = pcall(ask, question .. ": ")
  if tty then
    proc.run({ "stty", "echo" }, { quiet = true, check = false })
    M.io.output:write("\n")
  end
  if not ok then
    error(line, 0)
  end
  if line == nil then
    errors.throw("input", "brak danych wejściowych (EOF) dla hasła")
  end
  return line
end

--- select(pytanie, opcje, {default=indeks}) -> wartość, indeks
-- opcje: lista napisów albo {label=, value=}. Odpowiedź: numer albo początek etykiety.
function M.select(question, items, opts)
  opts = opts or {}
  local labels = {}
  for i, it in ipairs(items) do
    labels[i] = type(it) == "table" and (it.label or tostring(it.value)) or tostring(it)
  end
  local function result(i)
    local it = items[i]
    return (type(it) == "table" and it.value ~= nil) and it.value or labels[i], i
  end
  while true do
    M.io.output:write(question, "\n")
    for i, l in ipairs(labels) do
      M.io.output:write(("  %d) %s%s\n"):format(i, l, opts.default == i and "  (domyślnie)" or ""))
    end
    local line = ask("Wybór" .. (opts.default and (" [" .. opts.default .. "]") or "") .. ": ")
    if line == nil then
      if opts.default then
        return result(opts.default)
      end
      errors.throw("input", "brak danych wejściowych (EOF) dla wyboru: " .. question)
    end
    line = line:match("^%s*(.-)%s*$")
    if line == "" and opts.default then
      return result(opts.default)
    end
    local n = tonumber(line)
    if n and items[math.tointeger(n) or 0] then
      return result(math.tointeger(n))
    end
    local found
    for i, l in ipairs(labels) do
      if line ~= "" and l:lower():sub(1, #line) == line:lower() then
        if found then
          found = false
          break
        end
        found = i
      end
    end
    if found then
      return result(found)
    end
    M.io.output:write("Nie ma takiej opcji.\n")
  end
end

-- ---------------------------------------------------------------- pasek postępu

local Progress = {}
Progress.__index = Progress
Progress.__close = function(p)
  p:finish()
end

--- progress{total=, width=30, label="", stream=io.stderr, tty=auto} -> obiekt z :update(n) :inc(k) :finish(msg)
-- Bez total: licznik z kręcącym się znakiem. Poza terminalem rysuje tylko linię końcową.
function M.progress(opts)
  opts = opts or {}
  local stream = opts.stream or io.stderr
  local tty = opts.tty
  if tty == nil then
    tty = stream == io.stderr and core.isatty(2) or (stream == io.stdout and core.isatty(1))
  end
  return setmetatable({
    total = opts.total, width = opts.width or 30, label = opts.label or "", stream = stream,
    tty = tty, current = 0, t0 = core.monotonic(), last_draw = 0, spin = 0, done = false,
  }, Progress)
end

local function fmt_eta(p)
  if not p.total or p.current <= 0 then
    return ""
  end
  local elapsed = core.monotonic() - p.t0
  local eta = elapsed / p.current * (p.total - p.current)
  return " ETA " .. require("legendaryos.time").duration(eta)
end

function Progress:render()
  local label = self.label ~= "" and (self.label .. " ") or ""
  if self.total and self.total > 0 then
    local frac = math.min(1, math.max(0, self.current / self.total))
    local filled = math.floor(frac * self.width + 0.5)
    return ("%s[%s%s] %3d%% %d/%d%s"):format(label, ("#"):rep(filled), ("-"):rep(self.width - filled),
      math.floor(frac * 100 + 0.5), self.current, self.total, self.done and "" or fmt_eta(self))
  end
  self.spin = self.spin % 4 + 1
  return ("%s%s %d"):format(label, ("|/-\\"):sub(self.spin, self.spin), self.current)
end

function Progress:draw(force)
  if not self.tty or self.done then
    return
  end
  local now = core.monotonic()
  if not force and now - self.last_draw < 0.05 then
    return
  end
  self.last_draw = now
  self.stream:write("\r", self:render(), "\27[K")
  self.stream:flush()
end

function Progress:update(n)
  self.current = n
  self:draw(self.total ~= nil and n >= self.total)
  return self
end

function Progress:inc(k)
  return self:update(self.current + (k or 1))
end

function Progress:set_label(label)
  self.label = label
  self:draw(true)
  return self
end

--- finish(komunikat): domyka pasek (wypisuje końcową linię z nową linią). Idempotentne.
function Progress:finish(msg)
  if self.done then
    return
  end
  if self.total then
    self.current = math.max(self.current, 0)
  end
  self.done = true
  local line = msg or self:render()
  if self.tty then
    self.stream:write("\r", line, "\27[K\n")
  else
    self.stream:write(line, "\n")
  end
  self.stream:flush()
end

-- ---------------------------------------------------------------- generator uzupełniania powłoki

local function sq(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function sorted_names(spec)
  return M.command_names(spec)
end

local function flag_words(spec, inherited)
  local words = { "--help", "-h" }
  local function add(list)
    for _, f in ipairs(list or {}) do
      words[#words + 1] = "--" .. f.name
      if f.short then
        words[#words + 1] = "-" .. f.short
      end
      if (f.type == nil or f.type == "boolean") and f.name then
        words[#words + 1] = "--no-" .. f.name
      end
    end
  end
  add(inherited)
  add(spec.flags)
  if spec.version then
    words[#words + 1] = "--version"
  end
  return words
end

local function walk_tree(spec, path, inherited, visit)
  visit(path, spec, inherited)
  local merged = {}
  for _, f in ipairs(inherited or {}) do merged[#merged + 1] = f end
  for _, f in ipairs(spec.flags or {}) do merged[#merged + 1] = f end
  for _, name in ipairs(sorted_names(spec)) do
    walk_tree(spec.commands[name], path == "" and name or (path .. " " .. name), merged, visit)
  end
end

local function bash_completion(spec, prog)
  local fn = "_" .. prog:gsub("[^%w]", "_") .. "_complete"
  local cmds, opts, choices = {}, {}, {}
  walk_tree(spec, "", nil, function(path, node, inherited)
    local key = path == "" and "." or path
    cmds[#cmds + 1] = ("    [%s]=%s"):format(sq(key), sq(table.concat(sorted_names(node), " ")))
    opts[#opts + 1] = ("    [%s]=%s"):format(sq(key), sq(table.concat(flag_words(node, inherited), " ")))
    for _, f in ipairs(node.flags or {}) do
      if f.choices then
        choices[#choices + 1] = ("    [%s]=%s"):format(sq("--" .. f.name), sq(table.concat(f.choices, " ")))
      end
    end
  end)
  return table.concat({
    "# bash completion dla " .. prog .. "  (użycie: source <(" .. prog .. " --completion bash))",
    fn .. "() {",
    '  local cur="${COMP_WORDS[COMP_CWORD]}" prev="${COMP_WORDS[COMP_CWORD-1]}" path="" w next i',
    "  declare -A cmds=(", table.concat(cmds, "\n"), "  )",
    "  declare -A opts=(", table.concat(opts, "\n"), "  )",
    "  declare -A choices=(", table.concat(choices, "\n"), "  )",
    "  for ((i=1; i<COMP_CWORD; i++)); do",
    '    w="${COMP_WORDS[i]}"; [[ $w == -* ]] && continue',
    '    next="${path:+$path }$w"',
    '    if [[ -n "${cmds[$next]+x}" ]]; then path="$next"; fi',
    "  done",
    '  if [[ -n "${choices[$prev]+x}" ]]; then',
    '    COMPREPLY=($(compgen -W "${choices[$prev]}" -- "$cur")); return',
    "  fi",
    '  if [[ "$cur" == -* ]]; then',
    '    COMPREPLY=($(compgen -W "${opts[${path:-.}]}" -- "$cur"))',
    '  elif [[ -n "${cmds[${path:-.}]}" ]]; then',
    '    COMPREPLY=($(compgen -W "${cmds[${path:-.}]}" -- "$cur"))',
    "  else",
    '    COMPREPLY=($(compgen -f -- "$cur"))',
    "  fi",
    "}",
    "complete -o filenames -F " .. fn .. " " .. prog,
    "",
  }, "\n")
end

local function zsh_completion(spec, prog)
  local base = "_" .. prog:gsub("[^%w]", "_")
  local out = { "#compdef " .. prog, "# zsh completion dla " .. prog .. "  (użycie: " .. prog .. " --completion zsh > _" .. prog .. ")", "" }
  walk_tree(spec, "", nil, function(path, node, inherited)
    local fname = base .. (path == "" and "" or ("_" .. path:gsub(" ", "_"):gsub("[^%w_]", "_")))
    local lines = { fname .. "() {", "  local state line", "  local -a args" }
    local flags = {}
    local function add(list)
      for _, f in ipairs(list or {}) do
        local help = (f.help or ""):gsub("[%[%]']", "")
        local spec_s
        if f.type and f.type ~= "boolean" then
          local action = f.choices and ("(" .. table.concat(f.choices, " ") .. ")") or ""
          spec_s = ("--%s=[%s]:%s:%s"):format(f.name, help, f.type, action)
        else
          spec_s = ("--%s[%s]"):format(f.name, help)
        end
        flags[#flags + 1] = sq(spec_s)
        if f.short then
          local s2 = f.type and f.type ~= "boolean" and ("-%s+[%s]:%s:"):format(f.short, help, f.type) or ("-%s[%s]"):format(f.short, help)
          flags[#flags + 1] = sq(s2)
        end
      end
    end
    add(inherited)
    add(node.flags)
    flags[#flags + 1] = sq("(-h --help)" .. "{-h,--help}[pokaż pomoc]")
    local names = sorted_names(node)
    if #names > 0 then
      lines[#lines + 1] = "  _arguments -C \\"
      for _, f in ipairs(flags) do
        lines[#lines + 1] = "    " .. f .. " \\"
      end
      lines[#lines + 1] = "    '1: :->cmd' '*:: :->args'"
      lines[#lines + 1] = "  case $state in"
      lines[#lines + 1] = "    cmd)"
      lines[#lines + 1] = "      local -a cmds"
      lines[#lines + 1] = "      cmds=("
      for _, n in ipairs(names) do
        lines[#lines + 1] = "        " .. sq(n .. ":" .. ((node.commands[n].help or ""):gsub(":", "\\:"))) 
      end
      lines[#lines + 1] = "      )"
      lines[#lines + 1] = "      _describe -t commands 'polecenie' cmds ;;"
      lines[#lines + 1] = "    args)"
      lines[#lines + 1] = "      case $words[1] in"
      for _, n in ipairs(names) do
        lines[#lines + 1] = ("        %s) %s_%s ;;"):format(sq(n), fname, n:gsub("[^%w_]", "_"))
      end
      lines[#lines + 1] = "      esac ;;"
      lines[#lines + 1] = "  esac"
    else
      lines[#lines + 1] = "  _arguments \\"
      for _, f in ipairs(flags) do
        lines[#lines + 1] = "    " .. f .. " \\"
      end
      lines[#lines + 1] = "    '*:plik:_files'"
    end
    lines[#lines + 1] = "}"
    lines[#lines + 1] = ""
    for _, l in ipairs(lines) do
      out[#out + 1] = l
    end
  end)
  out[#out + 1] = base .. ' "$@"'
  out[#out + 1] = ""
  return table.concat(out, "\n")
end

local function fish_completion(spec, prog)
  local out = { "# fish completion dla " .. prog .. "  (użycie: " .. prog .. " --completion fish | source)", "complete -c " .. prog .. " -f" }
  walk_tree(spec, "", nil, function(path, node, inherited)
    local parts = {}
    for w in path:gmatch("%S+") do
      parts[#parts + 1] = w
    end
    local cond
    if #parts == 0 then
      cond = "__fish_use_subcommand"
    else
      cond = "__fish_seen_subcommand_from " .. parts[#parts]
    end
    for _, n in ipairs(sorted_names(node)) do
      out[#out + 1] = ("complete -c %s -n %s -a %s -d %s"):format(prog, sq(cond), sq(n), sq(node.commands[n].help or ""))
    end
    for _, f in ipairs(node.flags or {}) do
      local line = ("complete -c %s -n %s -l %s"):format(prog, sq(#parts == 0 and "true" or cond), f.name)
      if f.short then line = line .. " -s " .. f.short end
      if f.type and f.type ~= "boolean" then
        line = line .. " -r"
        if f.choices then line = line .. " -a " .. sq(table.concat(f.choices, " ")) end
      end
      if f.help then line = line .. " -d " .. sq(f.help) end
      out[#out + 1] = line
    end
  end)
  out[#out + 1] = ""
  return table.concat(out, "\n")
end

--- completion(spec, "bash"|"zsh"|"fish", prog) -> skrypt uzupełniania na podstawie specyfikacji cli.
-- cli.run wystawia go automatycznie jako `program --completion <powłoka>` (wyłącz: spec.completion = false).
function M.completion(spec, shell, prog)
  prog = prog or spec.name or (arg and arg[0] and arg[0]:match("[^/]+$")) or "program"
  if shell == "bash" then
    return bash_completion(spec, prog)
  elseif shell == "zsh" then
    return zsh_completion(spec, prog)
  elseif shell == "fish" then
    return fish_completion(spec, prog)
  end
  errors.throw("usage", "nieznana powłoka '" .. tostring(shell) .. "' (dostępne: bash, zsh, fish)", { prog = prog })
end

return M
