#!/usr/bin/env lua5.5
-- Przykład: backup katalogu do .tar.gz z rotacją, flagami i podkomendami — bez grama Basha.
--   ./examples/backup.lua create ~/projekty --keep 3 --out /tmp/backups
local L = require("legendaryos")
local fs, path, proc, log, cli, time = L.fs, L.path, L.proc, L.log, L.cli, L.time

local app = {
  name = "backup", version = "0.2", help = "Proste kopie zapasowe katalogów",
  flags = { { name = "out", short = "o", type = "string", default = "/tmp/backups", help = "katalog docelowy" } },
  commands = {
    create = {
      -- jedna instancja naraz (pidfile z flock): druga próba dostaje czytelny błąd

      help = "utwórz archiwum",
      flags = { { name = "keep", short = "k", type = "number", default = 5, help = "ile archiwów zostawić" } },
      args = { { name = "src" } },
      run = function(p)
        local src = path.abs(p.args.src)
        fs.mkdir_p(p.flags.out)
        local lock <close> = fs.pidfile(path.join(p.flags.out, ".backup.pid"))
        local stamp = time.format(nil, "%Y%m%d-%H%M%S")          -- bez zewnętrznego `date`
        local archive = path.join(p.flags.out, path.basename(src) .. "-" .. stamp .. ".tar.gz")
        local t, _ = time.measure(proc.run, { "tar", "-czf", archive, "-C", path.dirname(src), path.basename(src) }, { timeout = 600 })
        log.info("utworzono %s (%d B) w %s", archive, fs.size(archive), time.duration(t))
        fs.write(archive .. ".sha256", L.hash.file("sha256", archive) .. "  " .. path.basename(archive) .. "\n")
        -- rotacja: zostaw najnowsze N
        local all = fs.glob(path.join(p.flags.out, path.basename(src) .. "-*.tar.gz"))  -- (posortowane po nazwie = po czasie)
        for i = 1, #all - p.flags.keep do
          fs.rm(all[i])
          fs.rm_f(all[i] .. ".sha256")
          log.warn("usunięto stare: %s", all[i])
        end
      end,
    },
    list = {
      help = "pokaż archiwa",
      run = function(p)
        for _, f in ipairs(fs.glob(path.join(p.flags.out, "*.tar.gz"))) do
          print(string.format("%8d  %s", fs.size(f), f))
        end
      end,
    },
  },
}

L.main(function(args)
  return cli.run(app, args)
end)
