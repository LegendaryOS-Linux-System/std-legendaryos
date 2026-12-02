#!/usr/bin/env lua5.5
-- ============================================================================
--  Instalator std-legendaryos  (samodzielny skrypt: nie wymaga samej biblioteki)
--
--    lua5.5 install.lua                 # systemowo (root) albo do ~/.local (zwykły użytkownik)
--    lua5.5 install.lua --user          # zawsze do ~/.local
--    lua5.5 install.lua --prefix /opt/x # własny prefiks
--    lua5.5 install.lua --from-source   # zbuduj rdzeń lokalnie (cargo) zamiast pobierać
--    lua5.5 install.lua --core ./core.so# użyj gotowego pliku rdzenia
--    lua5.5 install.lua --uninstall     # odinstaluj
--    lua5.5 install.lua --help          # wszystkie opcje
-- ============================================================================

-- ----------------------------------------------------------------------------
--  KONFIGURACJA — TO MOŻESZ ZMIENIĆ
--
--  Adres, z którego pobierany jest skompilowany rdzeń Rust (GitHub Releases).
--  Placeholdery: {version} {os} {arch} {luaver}
--    {version} -> VERSION poniżej (albo --version), np. 0.2.0
--    {os}      -> linux
--    {arch}    -> x86_64 | aarch64
--    {luaver}  -> 5.5
--  Obok pliku .so oczekiwany jest opcjonalnie plik <adres>.sha256 z sumą kontrolną.
-- ----------------------------------------------------------------------------
local CORE_URL = "https://github.com/TWOJA-ORGANIZACJA/std-legendaryos/releases/download/v{version}/legendaryos-core-{os}-{arch}-lua{luaver}.so"
local VERSION = "0.2.0"
-- ----------------------------------------------------------------------------

local MODULE = "legendaryos"

-- ---------------------------------------------------------------- narzędzia

local function q(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local opts = { quiet = false, dry = false }

local function say(...)
  if not opts.quiet then
    print(...)
  end
end

local function die(msg, code)
  io.stderr:write("install.lua: ", msg, "\n")
  os.exit(code or 1)
end

local function sh(cmd)
  if opts.dry then
    say("  $ " .. cmd)
    return true
  end
  local ok = os.execute(cmd)
  return ok == true
end

local function capture(cmd)
  local p = io.popen(cmd .. " 2>/dev/null")
  if not p then
    return nil
  end
  local out = p:read("a")
  p:close()
  return (out:gsub("%s+$", ""))
end

local function exists(path)
  return os.execute("test -e " .. q(path)) == true
end

local function have(cmd)
  return os.execute("command -v " .. q(cmd) .. " >/dev/null 2>&1") == true
end

local function dirname(p)
  return p:match("^(.*)/[^/]*$") or "."
end

local function script_dir()
  local a0 = arg and arg[0] or "install.lua"
  local d = dirname(a0)
  local abs = capture("cd " .. q(d) .. " && pwd")
  return abs ~= "" and abs or d
end

-- ---------------------------------------------------------------- argumenty

local HELP = [[
Użycie: lua5.5 install.lua [opcje]

Instaluje bibliotekę std-legendaryos (pliki Lua + skompilowany rdzeń Rust).

Miejsce instalacji:
  --prefix DIR        prefiks instalacji (domyślnie /usr/local dla roota, w przeciwnym razie ~/.local)
  --user              zawsze instaluj do ~/.local (bez sudo)
  --system            zawsze instaluj do /usr/local
  --lua-version X.Y   wersja Lua w ścieżkach (domyślnie wersja uruchomionego interpretera)
  --destdir DIR       katalog tymczasowego korzenia (pakowanie), jak DESTDIR w make

Skąd rdzeń Rust (core.so):
  (domyślnie)         pobierz z GitHub Releases wg CORE_URL z początku tego pliku
  --version X.Y.Z     wersja wydania do pobrania (domyślnie: %s)
  --url SZABLON       własny adres/szablon ({version} {os} {arch} {luaver})
  --core PLIK         użyj gotowego pliku core.so (bez pobierania)
  --from-source       zbuduj lokalnie: cargo build --release (wymaga Rusta)
  --no-verify         nie sprawdzaj sumy kontrolnej sha256
  --require-checksum  przerwij, jeśli suma kontrolna jest niedostępna

Inne:
  --uninstall         usuń zainstalowane pliki
  --dry-run           tylko pokaż, co zostałoby zrobione
  --quiet             mniej komunikatów
  --print-env         wypisz export LUA_PATH/LUA_CPATH dla tego prefiksu i zakończ
  -h, --help          ta pomoc
]]

local cfg = {
  version = VERSION, url = CORE_URL, verify = true, require_checksum = false,
}

do
  local i = 1
  local function value(name)
    i = i + 1
    local v = arg[i]
    if v == nil then
      die("opcja " .. name .. " wymaga wartości", 2)
    end
    return v
  end
  while i <= #arg do
    local a = arg[i]
    local name, val = a:match("^(%-%-[%w%-]+)=(.*)$")
    if name then
      a = name
    end
    local function v()
      return val or value(a)
    end
    if a == "-h" or a == "--help" then
      io.write(HELP:format(VERSION))
      os.exit(0)
    elseif a == "--prefix" then cfg.prefix = v()
    elseif a == "--user" then cfg.prefix = (os.getenv("HOME") or die("brak $HOME", 2)) .. "/.local"; cfg.user = true
    elseif a == "--system" then cfg.prefix = "/usr/local"
    elseif a == "--lua-version" then cfg.luaver = v()
    elseif a == "--destdir" then cfg.destdir = v()
    elseif a == "--version" then cfg.version = v()
    elseif a == "--url" then cfg.url = v()
    elseif a == "--core" then cfg.core = v()
    elseif a == "--from-source" then cfg.from_source = true
    elseif a == "--no-verify" then cfg.verify = false
    elseif a == "--require-checksum" then cfg.require_checksum = true
    elseif a == "--uninstall" then cfg.uninstall = true
    elseif a == "--dry-run" then opts.dry = true
    elseif a == "--quiet" then opts.quiet = true
    elseif a == "--print-env" then cfg.print_env = true
    else
      die("nieznana opcja: " .. a .. " (zobacz --help)", 2)
    end
    i = i + 1
  end
end

-- ---------------------------------------------------------------- środowisko

cfg.luaver = cfg.luaver or (_VERSION:match("(%d+%.%d+)") or "5.5")
cfg.os = (capture("uname -s") or "linux"):lower()
do
  local m = capture("uname -m") or "x86_64"
  local map = { amd64 = "x86_64", x86_64 = "x86_64", arm64 = "aarch64", aarch64 = "aarch64" }
  cfg.arch = map[m] or m
end
if not cfg.prefix then
  if capture("id -u") == "0" then
    cfg.prefix = "/usr/local"
  else
    cfg.prefix = (os.getenv("HOME") or die("brak $HOME — podaj --prefix", 2)) .. "/.local"
    cfg.user = true
  end
end

local root = cfg.destdir or ""
local LUADIR = root .. cfg.prefix .. "/share/lua/" .. cfg.luaver
local CLIBDIR = root .. cfg.prefix .. "/lib/lua/" .. cfg.luaver
local LUA_TARGET = LUADIR .. "/" .. MODULE
local CORE_TARGET = CLIBDIR .. "/" .. MODULE .. "/core.so"

local function env_hint()
  local p = cfg.prefix
  return table.concat({
    ('export LUA_PATH="%s/share/lua/%s/?.lua;%s/share/lua/%s/?/init.lua;;"'):format(p, cfg.luaver, p, cfg.luaver),
    ('export LUA_CPATH="%s/lib/lua/%s/?.so;;"'):format(p, cfg.luaver),
  }, "\n")
end

if cfg.print_env then
  print(env_hint())
  os.exit(0)
end

local function writable_parent(path)
  local p = path
  while p ~= "" and p ~= "/" and not exists(p) do
    p = dirname(p)
  end
  return os.execute("test -w " .. q(p == "" and "/" or p)) == true
end

local function check_permissions()
  if opts.dry then
    return
  end
  if not (writable_parent(LUADIR) and writable_parent(CLIBDIR)) then
    die(("brak uprawnień do zapisu w %s — uruchom przez sudo albo użyj --user / --prefix"):format(cfg.prefix))
  end
end

-- ---------------------------------------------------------------- odinstalowanie

if cfg.uninstall then
  say("Odinstalowuję z " .. cfg.prefix .. " ...")
  check_permissions()
  sh("rm -rf " .. q(LUA_TARGET))
  sh("rm -rf " .. q(CLIBDIR .. "/" .. MODULE))
  say("Gotowe.")
  os.exit(0)
end

-- ---------------------------------------------------------------- źródła plików Lua

local here = script_dir()
local lua_src = here .. "/lua/" .. MODULE
if not exists(lua_src .. "/init.lua") then
  die("nie znaleziono " .. lua_src .. "/init.lua — uruchom install.lua z katalogu repozytorium")
end

-- ---------------------------------------------------------------- rdzeń Rust

local tmpdir = capture("mktemp -d") or die("nie można utworzyć katalogu tymczasowego")
local function cleanup()
  os.execute("rm -rf " .. q(tmpdir))
end

local function fail(msg)
  cleanup()
  die(msg)
end

local function render(template)
  return (template:gsub("{(%w+)}", {
    version = cfg.version, os = cfg.os, arch = cfg.arch, luaver = cfg.luaver,
  }))
end

local function download(u, dest)
  if have("curl") then
    return sh(("curl -fsSL --retry 3 --connect-timeout 20 -o %s %s"):format(q(dest), q(u)))
  elseif have("wget") then
    return sh(("wget -q -O %s %s"):format(q(dest), q(u)))
  end
  fail("potrzebne jest curl albo wget do pobrania rdzenia (albo użyj --core / --from-source)")
end

local function sha256_of(path)
  local out
  if have("sha256sum") then
    out = capture("sha256sum " .. q(path))
  elseif have("shasum") then
    out = capture("shasum -a 256 " .. q(path))
  end
  return out and out:match("^(%x+)")
end

local core_file

if cfg.core then
  if not exists(cfg.core) then
    fail("nie ma pliku rdzenia: " .. cfg.core)
  end
  core_file = cfg.core
  say("Rdzeń: " .. core_file .. " (podany ręcznie)")
elseif cfg.from_source then
  if not have("cargo") then
    fail("--from-source wymaga cargo (https://rustup.rs)")
  end
  say("Buduję rdzeń z źródeł (cargo build --release) ...")
  if not sh("cd " .. q(here) .. " && cargo build --release") then
    fail("kompilacja nie powiodła się")
  end
  core_file = here .. "/target/release/liblegendaryos_core.so"
  if not opts.dry and not exists(core_file) then
    fail("brak wyniku kompilacji: " .. core_file)
  end
else
  local url = render(cfg.url)
  if url:find("TWOJA%-ORGANIZACJA") then
    io.stderr:write("install.lua: UWAGA: CORE_URL nadal wskazuje na adres przykładowy:\n  " .. url .. "\n")
    io.stderr:write("  Zmień CORE_URL na początku install.lua (albo podaj --url / --core / --from-source).\n")
  end
  core_file = tmpdir .. "/core.so"
  say("Pobieram rdzeń: " .. url)
  if not download(url, core_file) then
    fail("nie udało się pobrać rdzenia z " .. url)
  end
  if cfg.verify and not opts.dry then
    local sumfile = tmpdir .. "/core.so.sha256"
    local have_sum = (have("curl") or have("wget")) and os.execute(
      (have("curl") and ("curl -fsSL --retry 2 -o %s %s >/dev/null 2>&1") or ("wget -q -O %s %s >/dev/null 2>&1"))
        :format(q(sumfile), q(url .. ".sha256"))) == true
    local expected
    if have_sum then
      local f = io.open(sumfile)
      if f then
        expected = f:read("a"):match("^(%x+)")
        f:close()
      end
    end
    if expected then
      local got = sha256_of(core_file)
      if not got then
        fail("brak sha256sum/shasum do weryfikacji (użyj --no-verify, jeśli ufasz źródłu)")
      end
      if got:lower() ~= expected:lower() then
        fail(("suma kontrolna się nie zgadza!\n  oczekiwano: %s\n  otrzymano:  %s"):format(expected, got))
      end
      say("Suma kontrolna sha256 OK.")
    elseif cfg.require_checksum then
      fail("brak pliku sumy kontrolnej pod " .. url .. ".sha256 (--require-checksum)")
    else
      io.stderr:write("install.lua: ostrzeżenie: brak sumy kontrolnej (" .. url .. ".sha256) — pomijam weryfikację\n")
    end
  end
end

-- ---------------------------------------------------------------- instalacja

say(("Instaluję do %s (Lua %s, %s/%s)"):format(cfg.prefix, cfg.luaver, cfg.os, cfg.arch))
check_permissions()

if not (sh("mkdir -p " .. q(LUA_TARGET)) and sh("mkdir -p " .. q(CLIBDIR .. "/" .. MODULE))) then
  fail("nie można utworzyć katalogów docelowych")
end

-- pliki Lua: najpierw do .new, potem podmiana (nie zostawiamy połówkowej instalacji)
local staging = LUA_TARGET .. ".new"
sh("rm -rf " .. q(staging))
if not (sh("mkdir -p " .. q(staging)) and sh(("cp %s/*.lua %s/"):format(q(lua_src), q(staging)))) then
  fail("kopiowanie plików Lua nie powiodło się")
end
sh(("chmod 644 %s/*.lua"):format(q(staging)))
sh("rm -rf " .. q(LUA_TARGET))
if not sh(("mv %s %s"):format(q(staging), q(LUA_TARGET))) then
  fail("nie można podmienić " .. LUA_TARGET)
end

local core_tmp = CORE_TARGET .. ".new"
if not (sh(("cp %s %s"):format(q(core_file), q(core_tmp))) and sh("chmod 755 " .. q(core_tmp)) and sh(("mv -f %s %s"):format(q(core_tmp), q(CORE_TARGET)))) then
  fail("nie można zainstalować " .. CORE_TARGET)
end

-- ---------------------------------------------------------------- weryfikacja

if not opts.dry and root == "" then
  local interp = arg[-1] or ("lua" .. cfg.luaver)
  local pp = ("%s/share/lua/%s/?.lua;%s/share/lua/%s/?/init.lua"):format(cfg.prefix, cfg.luaver, cfg.prefix, cfg.luaver)
  local cp = ("%s/lib/lua/%s/?.so"):format(cfg.prefix, cfg.luaver)
  local code = ("package.path=%q..';'..package.path; package.cpath=%q..';'..package.cpath; local L=require('legendaryos'); io.write(L._VERSION, ' / core ', L.core.version)"):format(pp, cp)
  local out = capture(q(interp) .. " -e " .. q(code))
  if out and out:match("core") then
    say("Sprawdzono: " .. out)
  else
    cleanup()
    die("instalacja się nie powiodła przy próbie `require`. Sprawdź, czy rdzeń pasuje do Lua " .. cfg.luaver .. " i architektury " .. cfg.arch)
  end
end

cleanup()

say("")
say("Zainstalowano std-legendaryos.")
if cfg.user or not exists("/usr/local/share/lua/" .. cfg.luaver) and cfg.prefix ~= "/usr/local" and cfg.prefix ~= "/usr" then
  say("Dopisz do ~/.bashrc (lub ~/.zshrc), jeśli Lua nie widzi tego prefiksu:")
  say(env_hint())
end
say("Test: lua" .. cfg.luaver .. " -e 'print(require(\"legendaryos\")._VERSION)'")
