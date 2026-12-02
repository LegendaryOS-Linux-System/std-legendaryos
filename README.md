# std-legendaryos

Biblioteka standardowa do **skryptowania w Lua 5.5 zamiast Basha**: procesy, potoki, równoległość, pliki, ścieżki, tekst, regex, JSON/TOML/YAML/INI/CSV, czas, HTTP, skróty kryptograficzne, argumenty CLI, sygnały i sprzątanie — jako zwykłe funkcje i tablice Lua.

```lua
#!/usr/bin/env lua5.5
local L = require("legendaryos")

L.main(function()
  local branch = L.capture({ "git", "rev-parse", "--abbrev-ref", "HEAD" })
  L.fs.with_tempdir(function(tmp)                         -- mktemp -d + trap EXIT
    L.run({ "git", "archive", "-o", tmp .. "/src.tar", branch }, { timeout = 60 })
    local n = L.capture({ { "tar", "-tf", tmp .. "/src.tar" }, { "wc", "-l" } })   -- potok, bez /bin/sh
    print(branch, n .. " plików")
  end)
end)
```

## Architektura: dlaczego Lua **+** Rust

W 100% czysta Lua **nie da się** zrobić tej biblioteki: standardowa Lua nie ma `fork/exec/waitpid`, `pipe`, `poll`, `chdir`, `setenv`, `stat`, `readdir`, `flock`, `inotify` ani sygnałów. Jedyne, co ma (`io.popen`, `os.execute`), zawsze przechodzi przez `/bin/sh -c` — czyli wraca cały ból z cytowaniem, którego chcemy uniknąć.

| Warstwa | Język | Co robi |
|---|---|---|
| `legendaryos.core` (`src/*.rs`, ~2,6 tys. linii z testami) | Rust (`mlua`, `libc`, `regex`, `sha1/sha2/md-5`) | **prymitywy systemowe**: spawn/pipe/wait/timeout/grupy procesów, poll, PTY, stat/readdir/chown/statvfs, flock, inotify, czas (strftime/strptime), regex, skróty. Zwraca `wartość` albo `nil, komunikat, errno`. |
| reszta (`lua/legendaryos/*.lua`, ~6,5 tys. linii) | **czysta Lua** | cała ergonomia: `mkdir_p`, `rm_rf`, `glob`, `walk`, potoki, pule procesów, parsery TOML/YAML/INI/CSV, klient HTTP (na `curl`), błędy, CLI, `defer`… |

Rdzeń jest zamierzenie cienki — gdybyś kiedyś chciał go przepisać (np. na C), zmieniasz jeden plik `.so`, a Lua nie zauważa różnicy.

## Instalacja

Trzy drogi. Wszystkie kładą pliki tam, gdzie Lua szuka ich domyślnie (`/usr/local/share/lua/5.5` i `/usr/local/lib/lua/5.5`).

### 1. `install.lua` — bez Rusta (pobiera gotowy rdzeń z GitHub Releases)

```sh
lua5.5 install.lua                  # root: /usr/local, zwykły użytkownik: ~/.local
lua5.5 install.lua --user           # zawsze ~/.local (bez sudo)
lua5.5 install.lua --prefix /opt/x  # własny prefiks
lua5.5 install.lua --uninstall      # odinstaluj
lua5.5 install.lua --help           # wszystkie opcje
```

**Na samej górze `install.lua` jest zmienna `CORE_URL`** (oraz `VERSION`) — tam ustawiasz adres wydań na GitHubie. Placeholdery: `{version}`, `{os}`, `{arch}` (`x86_64`/`aarch64`), `{luaver}`:

```lua
local CORE_URL = "https://github.com/TWOJA-ORGANIZACJA/std-legendaryos/releases/download/v{version}/legendaryos-core-{os}-{arch}-lua{luaver}.so"
local VERSION = "0.2.0"
```

Instalator sam sprawdza sumę kontrolną (`<CORE_URL>.sha256`; `--no-verify` / `--require-checksum`), instaluje atomowo (najpierw `.new`, potem podmiana), na końcu robi `require("legendaryos")` jako test i podpowiada `export LUA_PATH/LUA_CPATH`, gdy prefiks nie jest domyślny. Inne źródła rdzenia: `--core ./core.so` (gotowy plik), `--from-source` (`cargo build --release`), `--url SZABLON`, `--version X.Y.Z`. `--dry-run` tylko pokazuje, co by zrobił; `--destdir` służy do pakowania.

Pliki wydania, których oczekuje instalator (robi je workflow `release.yml` po wypchnięciu tagu `vX.Y.Z`):

```
legendaryos-core-linux-x86_64-lua5.5.so   + .sha256
legendaryos-core-linux-aarch64-lua5.5.so  + .sha256
```

### 2. `make` — ze źródeł

Wymagania: Lua **5.5**, Rust (`cargo`), `make`.

```sh
make test                  # zbuduj i uruchom testy Lua
make rust-test             # testy jednostkowe Rusta (wbudowana Lua)
sudo make install          # → /usr/local
make install-user          # → ~/.local (+ wypisze export LUA_PATH/LUA_CPATH)
make install-lua ARGS=--user   # to samo co lua5.5 install.lua --user
make check                 # to, co robi CI: fmt + rust-test + test
```

### Gdzie to musi leżeć?

`require` szuka w `package.path` (`.lua`) i `package.cpath` (`.so`). Dlatego:

```
/usr/local/share/lua/5.5/legendaryos/*.lua      ← kod Lua   (init.lua = require("legendaryos"))
/usr/local/lib/lua/5.5/legendaryos/core.so      ← rdzeń Rust (require("legendaryos.core"))
```

* **Nie** do `/usr/lib/` — to katalog pakietów dystrybucji. `/usr/local` jest na rzeczy instalowane ręcznie i jest w domyślnej ścieżce.
* **Bez roota:** `--user` / `make install-user` instaluje do `~/.local`; dopisz dwie linie `export LUA_PATH=… LUA_CPATH=…` do `~/.bashrc` (`;;` = „dołącz domyślne ścieżki”). `lua5.5 install.lua --user --print-env` wypisze je za Ciebie.
* Jeśli `require` nie działa, `lua` wypisuje wszystkie sprawdzone ścieżki — najszybsza diagnostyka.
* Plik `.so` musi pasować do wersji interpretera (5.5) i architektury.

Skrypt wykonywalny: `#!/usr/bin/env lua5.5` + `chmod +x`.

## Moduły

| Moduł | Przykłady |
|---|---|
| **proc** | `run`, `capture`, `lines`, `json`, `pipe`, `spawn`, `which`, `shell`, `pty`, `poll`, `wait_any`, `wait_all`, `parallel`, `pool` |
| **fs** | `read`, `write`, `write_atomic`, `ls`, `mkdir_p`, `rm_rf`, `cp_r`, `mv`, `glob`, `walk`, `chmod`, `chown`, `mkfifo`, `df`, `lock`, `pidfile`, `watch`, `with_tempdir` |
| **path** | `join`, `dirname`, `basename`, `ext`, `stem`, `normalize`, `relative`, `abs`, `expanduser` |
| **text** | `lines`, `split`, `fields`, `trim`, `replace`, `grep` (także regex), `template`, `table`, `indent`, `dedent` |
| **re** | wyrażenia regularne (silnik Rust `regex`): `test`, `find`, `match`, `gsub`, `gmatch`, `split`, `escape` |
| **json / toml / yaml / ini / csv** | `decode`, `encode`, `load`, `save` |
| **time** | `now`, `format`, `parse`, `parse_iso`, `iso`, `add`, `start_of`, `duration`, `parse_duration`, `measure`, `stopwatch`, `sleep` |
| **hash / base64 / hex / url** | `sha256`, `md5`, `hmac`, `file`, `verify`; `encode`/`decode`; `parse`, `build`, `join`, `query_*` |
| **http** | `get`, `post`, `put`, `patch`, `delete`, `head`, `json`, `download` (na `curl`) |
| **sys** | `uname`, `hostname`, `cpu_count`, `user`, `group`, `whoami`, `home`, `uptime`, `loadavg`, `meminfo` |
| **env** | `get`, `set`, `unset`, `require`, `vars.HOME`, `prepend_path` |
| **ctx** | `main`, `with_dir`, `with_env`, `scope`/`defer`, `closer` (`<close>`), `exit`, `retry` |
| **cli** | flagi, podkomendy, `--help`, `confirm`, `input`, `select`, `password`, `progress`, `completion` |
| **sig** | `on`, `catch`, `poll`, `sleep`, `send`, `ignore`, `reset` |
| **log** | `info`/`warn`/`error`/`debug`, `with`, tryb JSON, znaczniki czasu, plik |
| **errors** | `try`, `throw`, `catch`, `finally`, `wrap`, `is`, `errno`, `format` |

Moduły nowe w 0.2 (`time`, `re`, `hash`, `hex`, `base64`, `url`, `toml`, `yaml`, `ini`, `csv`, `http`, `sys`, `pool`) ładują się **leniwie** — `L.time` kosztuje dopiero przy pierwszym użyciu. `require("legendaryos.prelude")` wstawia najczęstsze moduły i skróty do `_G`.

### proc — polecenia bez shella

```lua
L.run({ "rsync", "-av", src, dst })                  -- argv jako tablica: spacje/`$`/`*` w argumentach są bezpieczne
L.run("git commit -m 'msg'")                         -- napis dzielony jak w shellu, ale BEZ ekspansji (nie ma `;`, `|`, `$X`)
local r = L.run({ "make" }, { check = false, capture = true })
if not r.ok then print(r.code, r.err) end            -- r = { ok, code, signal, out, err, argv, stages, timed_out }
L.run({ "make" }, { env = { CC = "clang", DEBUG = false }, cwd = "build", quiet = true })

L.capture({ "uname", "-r" })                         -- stdout bez końcowych \n, jak $(...)
L.run({ { "ps", "aux" }, { "grep", "lua" }, { "wc", "-l" } })   -- potok (pipefail domyślnie włączony)
local p = L.spawn({ "tail", "-f", log }, { stdout = "pipe" })   -- proces w tle: p:lines(), p:kill(), p:wait()
```

#### Timeout i grupy procesów

```lua
L.run({ "make", "-j8" }, { timeout = 600 })          -- po 10 min: SIGTERM do CAŁEJ grupy, po kill_after (2 s) SIGKILL
local r = L.run(cmd, { timeout = 5, check = false, capture = true })
if r.timed_out then ... end                          -- r.code == 124 (jak timeout(1)), r.signal = sygnał, którym zabito
-- bez check = false: błąd rodzaju "timeout" (e.code == 124)
L.run(cmd, { timeout = 5, timeout_signal = "INT", kill_after = 10 })

local c = L.spawn({ "sh", "-c", "serwer & worker" }, { pgroup = true })   -- własna grupa; setsid = true: nowa sesja
c:kill_group("TERM"); c:wait_timeout(3)              -- false = nadal działa, w przeciwnym razie kod, sygnał
```

Z `timeout` proces dostaje własną grupę (można wyłączyć `pgroup = false`), dzięki czemu giną też potomkowie, które trzymałyby otwarty potok.

#### Równoległość: `parallel`, `pool`, `poll`, `wait_any`

```lua
local res = L.parallel({
  { "sleep", "1" },
  { cmd = { "sh", "-c", "curl -s example.com" }, timeout = 5 },   -- opcje per zadanie
}, { jobs = 4 })                                     -- wyniki w kolejności zgłoszenia; błąd zbiorczy, gdy któreś zawiodło
for _, r in ipairs(res) do print(r.ok, r.code, r.out, r.err, r.duration) end

local pool = L.proc.pool({ jobs = 2, fail_fast = true, check = false })
pool:submit({ "make", "a" }, { on_done = function(r) print(r.ok) end, on_output = function(job, which, chunk) io.write(chunk) end })
local first = pool:wait_any(10)                      -- pierwszy zakończony Result albo nil po timeoucie
local all = pool:wait_all()                          -- + pool:cancel(), pool:pending(), pool:results()

-- niski poziom: poll na stdout i stderr jednego procesu naraz (bez zakleszczeń)
local ready = L.proc.poll({ { c, "out" }, { c, "err" } }, 5)   -- indeksy gotowe do czytania
local i, code = L.proc.wait_any({ c1, c2 }, 30)
```

Pula czyta wszystkie potoki jednym `poll(2)`, więc duże wyjście nie powoduje zakleszczenia. Napis jako polecenie jest dzielony jak w `run` — shella użyj jawnie: `{ "sh", "-c", "a | b" }`.

#### PTY (ssh, sudo, REPL-e, programy wymagające terminala)

```lua
local p = L.proc.pty({ "ssh", "host" }, { rows = 24, cols = 80 })
p:expect("password:", { timeout = 10 }); p:send(haslo)
local m, before = p:expect("\\$ $", { regex = true })    -- dosłownie albo regex; błąd "timeout" gdy się nie doczeka
p:resize(50, 160); p:read(4096, 0.5)                  -- napis | false (timeout) | nil (koniec)
p:wait(); p:close()                                   -- albo: local p <close> = L.proc.pty(...)
```

### fs — nowości

```lua
L.fs.chown(path, "www-data", "www-data", { recursive = true })   -- nazwy lub uid/gid; nil = bez zmiany
L.fs.mkfifo("/tmp/kolejka"); L.fs.df("/")             -- { total, used, free, avail, percent, inodes, … }

local l <close> = L.fs.lock("/tmp/x.lock", { timeout = 5 })     -- flock; shared = true; wait = false -> try_lock
L.fs.with_lock("/tmp/x.lock", function() ... end)
local pid <close> = L.fs.pidfile("/run/app.pid")         -- druga instancja: błąd "lock" z polem pid

local w = L.fs.watch("src", { recursive = true, events = { "create", "modify", "delete", "move" } })
for ev in w:events() do print(ev.path, table.concat(ev.types, ","), ev.is_dir) end   -- w:next(timeout), w:close()
```

### time

```lua
local t = L.time
t.format(nil, "%Y-%m-%d %H:%M:%S.%L")                -- strftime; %f mikro-, %L mili-, %N nanosekundy
t.format(ts, "%H:%M", { tz = "Europe/Warsaw" })      -- albo utc = true
t.parse("2024-02-29 12:30", "%Y-%m-%d %H:%M"); t.parse_iso("2024-02-29T12:30:45+01:00")
t.iso(ts, { utc = true, ms = true })
t.add(ts, { months = 1, days = -3 }); t.start_of(ts, "week")        -- tydzień od poniedziałku
t.duration(3725) --> "1h02m05s";  t.parse_duration("1h30m") --> 5400
local sek, wynik = t.measure(function() ... end)     -- albo t.stopwatch()
```

### Regex, tekst, kodowanie

```lua
local re = L.re                                      -- składnia jak grep -E / PCRE bez lookaround
re.gsub("2024-02-29", "(?P<y>\\d+)-(?P<m>\\d+)-(?P<d>\\d+)", "${d}.${m}.${y}")
re.gsub("a1b22", "\\d+", function(m) return "<" .. m[0] .. ">" end)  -- funkcja, tablica albo napis z $1
local m = re.match(s, "(?P<key>\\w+)=(\\d+)", nil, "i")  -- m[0], m[1], m.named.key, m.start, m.finish; flagi: i m s x U u
for k, v in re.gmatch("a=1, b=2", "(\\w)=(\\d)") do ... end
L.text.grep(src, "^err\\d+", { regex = true, flags = "i" })

L.hash.sha256("abc"); L.hash.file("sha256", "plik"); L.hash.hmac("sha256", klucz, dane); L.hash.verify("sha256", "plik", hex)
L.base64.encode(s, { url = true }); L.hex.encode(s); L.url.encode("a b"); L.url.join(base, "../x?y=1")
```

### Formaty danych

```lua
local cfg = L.toml.load("app.toml")                  -- TOML 1.0 (daty jako napisy); toml.encode / toml.save
local y = L.yaml.decode(text)                        -- praktyczny podzbiór YAML; null == yaml.null (== json.null)
L.yaml.decode_all(text)                              -- wiele dokumentów
local ini = L.ini.load("php.ini", { nested = true })
local rows = L.csv.load("dane.csv", { header = true, types = true })     -- RFC 4180, BOM, CRLF, cudzysłowy
```

YAML **nie** obsługuje kotwic/aliasów, tagów (`!!`), kluczy złożonych (`?`) ani wieloliniowych napisów w cudzysłowach — rzuca wtedy czytelny błąd z numerem linii.

### http (przez `curl`)

```lua
local r = L.http.get("https://api.example.com/x", { query = { a = 1 }, bearer = token, timeout = 10 })
r.status, r.ok, r:header("content-type"), r:json(), r.body
L.http.post(url, { json = { a = 1 } })               -- albo form = {…}, body = "…", files = { pole = "plik" }
L.http.json(url)                                     -- GET + zdekodowane ciało
L.http.download(url, "plik.tgz", { sha256 = "…" })   -- atomowo (.part → rename) + weryfikacja sumy
```

Status ≥ 400 rzuca błąd `http` (z `status`, `response`); `check = false` zwraca odpowiedź. Błąd sieci niesie `curl_code`. Sekrety (`bearer`, `basic`) trafiają do `curl` przez plik 0600, a nie przez argv, więc nie widać ich w `ps`.

### CLI: pytania, postęp, uzupełnianie

```lua
cli.confirm("Usunąć?", { default = false })          -- [t/N]; EOF = default
cli.input("Port", { default = "80", validate = function(v) return tonumber(v) ~= nil, "liczba!" end })
local val, i = cli.select("Typ", { "a", { label = "B", value = 2 } }, { default = 1 })
cli.password("Hasło")                                -- bez echa na TTY
local bar = cli.progress{ total = 100, label = "pobieranie" }; bar:inc(); bar:finish()   -- poza TTY tylko linia końcowa
```

Pytania idą na **stderr** (stdout zostaje czysty dla potoków). Każdy program oparty o `cli.run` dostaje za darmo `program --completion bash|zsh|fish` (wyłączenie: `completion = false` w specyfikacji):

```sh
source <(program --completion bash)
program --completion zsh > ~/.zfunc/_program
```

### log

```lua
log.configure{ level = "debug", time = true, format = "json", file = "/var/log/app.log" }
log.with({ job = "x" }).info("start %d", 1)          -- {"time":…,"level":"info","msg":"start 1","job":"x"}
```

Z środowiska: `LEGENDARY_LOG` (poziom), `LEGENDARY_LOG_FORMAT=json`, `LEGENDARY_LOG_TIME=1` (albo własny format strftime), `LEGENDARY_LOG_FILE`. Plik zawsze ma znaczniki czasu i nigdy kolorów.

### Błędy: zasady, `catch`, debug

* Wszystko, co może się nie udać, **rzuca wyjątek** (jak `set -e`). Wyjątek to tabela z polami `kind`, `message` + kontekst (`code`, `argv`, `path`, `errno`, `err`…); niezłapiony drukuje się czysto.
* Wyjątek od tego: `check = false` w `proc.run` oraz predykaty (`fs.exists`, `fs.is_dir`…), które nigdy nie rzucają.
* `errors.try(fn)` → `wynik` albo `nil, err`; `errors.catch(fn, { proc = function(e) … end, _ = function(e) … end })` obsługuje błędy wg rodzaju; `errors.wrap(err, "kontekst")` dopisuje kontekst i zachowuje `cause`.
* `ctx.retry(fn, { tries = 5, delay = 1, backoff = 2, max_delay = 30, jitter = 0.2, retry_if = …, on_retry = … })`.
* **`LEGENDARY_DEBUG=1`**: błędy niosą traceback z miejsca rzucenia, a `main` drukuje pola błędu, łańcuch przyczyn i stos (`kind=proc code=3 argv=make test` …).
* Nieistniejące polecenie to zawsze błąd `spawn`, nie „kod 127”.

### main, sprzątanie, sygnały

```lua
L.main(function(args)                                -- sprząta, drukuje „prog: komunikat”, kod wyjścia = kod nieudanego polecenia
  L.scope(function(defer)
    local tmp = L.fs.mktemp_dir(); defer(function() L.fs.rm_rf(tmp) end)
    ...                                              -- defer: LIFO, wykona się też po błędzie i po L.exit(n)
  end)
  return 0
end)
```

Ctrl-C działa „za darmo”: interpreter `lua` zamienia SIGINT w błąd, więc `scope`/`with_dir`/`with_tempdir` sprzątają. Dla pozostałych sygnałów: `sig.on("TERM", fn)` — handlery uruchamiają się **kooperacyjnie** w `sig.poll()` / `sig.sleep()` (asynchroniczne wywołanie Lua z handlera sygnału byłoby niebezpieczne).

## Przykłady (`examples/`)

| Plik | Pokazuje |
|---|---|
| `backup.lua` | podkomendy, pidfile, `time`, timeout, sha256, rotacja |
| `parallel_checks.lua` | `parallel`, timeouty, raport zbiorczy |
| `watch.lua` | `fs.watch` + debounce, uruchamianie polecenia po zmianach |
| `config.lua` | TOML ↔ YAML ↔ INI ↔ CSV |
| `interactive.lua` | `confirm`/`input`/`select`/`progress`, `--completion` |
| `api.lua` | `http`, `retry`, `hash`, `base64` |
| `bash_vs_lua.lua` | porównanie z Bashem |

## Ograniczenia (stan 0.2)

* Tylko **Linux** dla `inotify` (`fs.watch`) i `/proc` (`sys.uptime`/`meminfo`/`loadavg`); reszta rdzenia to POSIX. macOS: niesprawdzone (nazwa `.so` vs `.dylib` w Makefile).
* `http` wymaga `curl` ≥ 7.55 w `PATH`; nie ma strumieniowego odbioru ciała (poza `output =` / `download`).
* YAML to podzbiór (patrz wyżej); TOML zwraca daty jako napisy.
* Regex: silnik Rust `regex` — bez lookaround i odwołań wstecznych (gwarantuje to liniowy czas działania).
* `pool`/`parallel` działają w jednym wątku na jednym `poll(2)`; polecenia są zwykłymi procesami (bez ograniczania pamięci/CPU).
* Sygnały: kooperacyjne (patrz wyżej). `trap` z Basha na asynchroniczne wykonanie kodu nie istnieje z założenia.
* `fs.glob` nie obsługuje klas POSIX (`[[:alpha:]]`), a `**` nie wchodzi do katalogów ukrytych.
* Zbudowane i przetestowane z Lua **5.5.0** i `mlua 0.12` (feature `lua55`).

## Testy, CI i wydania

```sh
make check            # fmt-check + 17 testów Rusta + 161 testów Lua
make test ONLY=pool   # jeden plik testów (tests/test_pool.lua)
```

* `.github/workflows/build.yml` — na `push`/PR: Lua 5.5 ze źródeł, `cargo fmt --check`, clippy, `cargo test`, `make test`, test `install.lua` (x86_64 i aarch64).
* `.github/workflows/release.yml` — po tagu `vX.Y.Z` (musi zgadzać się z `Cargo.toml`): buduje rdzeń dla linux x86_64/aarch64 i publikuje go z sumami `.sha256` jako GitHub Release — dokładnie te pliki pobiera `install.lua`.
* `Cargo.lock` jest w repozytorium (to `cdylib`, ale wydania mają być powtarzalne).

Testy Rusta uruchamiają prawdziwą Lua przez `mlua` z cechą `vendored` (`cargo test --no-default-features --features vendored`), bo moduł budowany do ładowania przez `require` (cecha `module`) nie linkuje się samodzielnie.

Struktura: `src/` (Rust: `fsx`, `procx`, `pollx`, `ptyx`, `inotifyx`, `timex`, `regexx`, `hashx`, `sysx`, `util`, `tests`), `lua/legendaryos/` (Lua), `tests/`, `examples/`, `install.lua`.

## Licencja

GPL-3.0 (plik `LICENSE`). Uwaga: GPL obejmuje też skrypty, które ją `require`-ują i są dystrybuowane; jeśli chcesz, żeby można jej używać w zamkniętych narzędziach, rozważ LGPL/MIT.
