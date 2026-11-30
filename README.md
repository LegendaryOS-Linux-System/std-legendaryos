# std-legendaryos

Biblioteka standardowa do **skryptowania w Lua 5.5 zamiast Basha**: procesy, potoki, pliki, ścieżki, tekst, JSON, argumenty CLI, sygnały i sprzątanie — jako zwykłe funkcje i tablice Lua.

```lua
#!/usr/bin/env lua5.5
local L = require("legendaryos")

L.main(function()
  local branch = L.capture({ "git", "rev-parse", "--abbrev-ref", "HEAD" })
  L.fs.with_tempdir(function(tmp)                         -- mktemp -d + trap EXIT
    L.run({ "git", "archive", "-o", tmp .. "/src.tar", branch })
    local n = L.capture({ { "tar", "-tf", tmp .. "/src.tar" }, { "wc", "-l" } })   -- potok, bez /bin/sh
    print(branch, n .. " plików")
  end)
end)
```

## Architektura: dlaczego Lua **+** Rust

W 100% czysta Lua **nie da się** zrobić tej biblioteki: standardowa Lua nie ma `fork/exec/waitpid`, `pipe`, `chdir`, `setenv`, `stat`, `readdir` ani sygnałów. Jedyne, co ma (`io.popen`, `os.execute`), zawsze przechodzi przez `/bin/sh -c` — czyli wraca cały ból z cytowaniem, którego chcemy uniknąć.

Dlatego podział jest taki:

| Warstwa | Język | Co robi |
|---|---|---|
| `legendaryos.core` (`src/*.rs`, ~800 linii) | Rust (`mlua`, `libc`) | **tylko prymitywy systemowe**: spawn/pipe/wait, stat, readdir, mkdir, chdir, setenv, sygnały… Zwraca `wartość` albo `nil, komunikat, errno`. |
| reszta (`lua/legendaryos/*.lua`, ~2200 linii) | **czysta Lua** | cała ergonomia: `mkdir_p`, `cp_r`, `rm_rf`, `glob`, `walk`, potoki, opcje, błędy, JSON, CLI, `defer`… |

Rdzeń jest zamierzenie cienki — gdybyś kiedyś chciał go przepisać (np. na C), zmieniasz jeden plik `.so`, a Lua nie zauważa różnicy.

## Instalacja

Wymagania: Lua **5.5**, Rust (`cargo`), `make`.

```sh
git clone … && cd std-legendaryos
make test                  # zbuduj i uruchom testy
sudo make install          # → /usr/local  (domyślne ścieżki Lua, nic więcej nie trzeba)
```

### Gdzie to musi leżeć?

`require` szuka w `package.path` (pliki `.lua`) i `package.cpath` (pliki `.so`). Standardowe `lua` zbudowane ze źródeł ma:

```
package.path  = /usr/local/share/lua/5.5/?.lua;/usr/local/share/lua/5.5/?/init.lua;…
package.cpath = /usr/local/lib/lua/5.5/?.so;…
```

Dlatego `make install` kładzie:

```
/usr/local/share/lua/5.5/legendaryos/*.lua      ← kod Lua   (init.lua = require("legendaryos"))
/usr/local/lib/lua/5.5/legendaryos/core.so      ← rdzeń Rust (require("legendaryos.core"))
```

* **Nie** do `/usr/lib/` — to katalog pakietów dystrybucji (Debian/Ubuntu: `/usr/share/lua/5.5` i `/usr/lib/<arch>/lua/5.5`). `/usr/local` jest przeznaczone na rzeczy instalowane ręcznie i jest w domyślnej ścieżce.
* **Bez roota:** `make install-user` instaluje do `~/.local` i wypisuje dwie linie `export LUA_PATH=… LUA_CPATH=…` do wklejenia do `~/.bashrc`. (`;;` na końcu = „dołącz domyślne ścieżki”.)
* **Wybór prefiksu:** `make install PREFIX=/opt/lua` (i analogicznie ustaw `LUA_PATH`/`LUA_CPATH`).
* Jeśli `require` nie działa, `lua` wypisuje wszystkie sprawdzone ścieżki — to najszybsza diagnostyka.
* Plik `.so` musi pasować do wersji interpretera (tu: 5.5) i być ładowany przez binarkę `lua`, która eksportuje symbole API (standardowa budowa tak robi).

Skrypt wykonywalny: `#!/usr/bin/env lua5.5` + `chmod +x` (nazwa binarki to `lua5.5` albo `lua` — zależnie od systemu).

## Moduły

| Moduł | Przykłady |
|---|---|
| **proc** | `run`, `capture`, `lines`, `json`, `pipe`, `spawn`, `exec`, `which`, `shell`, `split`, `quote` |
| **fs** | `read`, `write`, `write_atomic`, `ls`, `mkdir_p`, `rm_rf`, `cp_r`, `mv`, `glob`, `walk`, `chmod`, `touch`, `with_tempdir`, … |
| **path** | `join`, `dirname`, `basename`, `ext`, `stem`, `normalize`, `relative`, `abs`, `expanduser` |
| **text** | `lines`, `split`, `fields`, `trim`, `replace`, `grep`, `template`, `table`, `indent`, `dedent` |
| **json** | `encode` (z `indent`), `decode`, `null`, `object` |
| **env** | `get`, `set`, `unset`, `require`, `vars.HOME`, `prepend_path` |
| **ctx** | `main`, `with_dir`, `with_env`, `scope`/`defer`, `closer` (`<close>`), `exit` |
| **cli** | flagi `--x`, `-x`, `--x=1`, `--no-x`, `-abc`, podkomendy, `--help` generowany automatycznie |
| **sig** | `on`, `catch`, `poll`, `sleep`, `send`, `ignore`, `reset` |
| **log** | `info`, `warn`, `error`, `debug` (kolory tylko na TTY) |
| **errors** | `try`, `throw`, `finally`, `is`, `errno` |

`require("legendaryos.prelude")` opcjonalnie wstawia `run`, `capture`, `fs`, `path`… do `_G`, żeby skrypt wyglądał jak shell.

### proc — polecenia bez shella

```lua
L.run({ "rsync", "-av", src, dst })                  -- argv jako tablica: spacje/`$`/`*` w argumentach są bezpieczne
L.run("git commit -m 'msg'")                         -- napis dzielony jak w shellu, ale BEZ ekspansji
local r = L.run({ "make" }, { check = false, capture = true })
if not r.ok then print(r.code, r.err) end            -- r = { ok, code, signal, out, err, argv, stages }
L.run({ "cat" }, { input = "dane na stdin" })
L.run({ "make" }, { env = { CC = "clang", DEBUG = false }, cwd = "build", quiet = true })

L.capture({ "uname", "-r" })                         -- stdout bez końcowych \n, jak $(...)
L.lines({ "ls", "-1" })                              -- lista linii
L.proc.json({ "docker", "inspect", id })             -- zdekodowany JSON

L.run({ { "ps", "aux" }, { "grep", "lua" }, { "wc", "-l" } })   -- potok (pipefail domyślnie włączony)

local p = L.spawn({ "tail", "-f", log }, { stdout = "pipe" })   -- proces w tle, strumieniowo
for line in p:lines() do ... end                     -- p:kill("TERM"), p:wait(), p:write(), p:close_stdin()
```

### Zasady błędów (jedna, spójna)

* Wszystko, co może się nie udać, **rzuca wyjątek** (jak `set -e`). Wyjątek to tabela z polami `kind`, `message` + kontekst (`code`, `argv`, `path`, `errno`, `err`…); niezłapiony drukuje się czysto.
* Wyjątek od tego: `check = false` w `proc.run` oraz predykaty (`fs.exists`, `fs.is_dir`…), które nigdy nie rzucają.
* `L.try(fn)` zwraca `wynik` albo `nil, err`; `L.errors.is(err, "proc")` rozpoznaje rodzaj.
* Nieistniejące polecenie to zawsze błąd `spawn` (jak w Pythonie), nie „kod 127”.

### main, sprzątanie, sygnały

```lua
L.main(function(args)                                -- sprząta, drukuje „prog: komunikat”, kod wyjścia = kod nieudanego polecenia
  L.scope(function(defer)
    local tmp = L.fs.mktemp_dir(); defer(function() L.fs.rm_rf(tmp) end)
    ...                                              -- defer: LIFO, wykona się też po błędzie i po L.exit(n)
  end)
  local _ <close> = L.closer(function() print("koniec") end)   -- natywne <close> z Lua 5.4+
  return 0
end)
```

Ctrl-C działa „za darmo”: interpreter `lua` zamienia SIGINT w błąd, więc `scope`/`with_dir`/`with_tempdir` sprzątają. Dla pozostałych sygnałów: `sig.on("TERM", fn)` — handlery uruchamiają się **kooperacyjnie** w `sig.poll()` / `sig.sleep()` (asynchroniczne wywołanie Lua z handlera sygnału byłoby niebezpieczne).

## Ograniczenia (stan 0.1)

* Tylko **Linux/Unix** (rdzeń używa POSIX). macOS prawdopodobnie zadziała po zmianie nazwy `.so` → `.dylib`/`.so` w Makefile; niesprawdzone.
* Brak `timeout` dla poleceń, brak PTY, brak `inotify`, brak `chown`/`flock` — łatwo dorzucić jako kolejne prymitywy w `src/`.
* Sygnały: patrz wyżej (kooperacyjne). `trap` z bash na asynchroniczne wykonanie kodu nie istnieje z założenia.
* `fs.glob` nie obsługuje klas POSIX (`[[:alpha:]]`), a `**` nie wchodzi do katalogów ukrytych (jak w bashu z `globstar`).
* Zbudowane i przetestowane z Lua **5.5.0** i `mlua 0.12` (feature `lua55`).

## Testy i rozwój

```sh
make test      # 58 testów: path, text, json, fs, proc, env/ctx, sig, cli
```

Struktura: `src/` (Rust: `fsx.rs`, `procx.rs`, `sysx.rs`), `lua/legendaryos/` (Lua), `tests/`, `examples/`.

## Licencja

GPL-3.0 (plik `LICENSE`). Uwaga: GPL obejmuje też skrypty, które ją `require`-ują i są dystrybuowane; jeśli chcesz, żeby można jej używać w zamkniętych narzędziach, rozważ LGPL/MIT.
