#!/usr/bin/env lua5.5
-- Przykład: klient HTTP (curl pod spodem) z ponawianiem, JSON, sumą kontrolną i atomowym pobieraniem.
--   ./examples/api.lua https://api.github.com/repos/lua/lua
local L = require("legendaryos")
local http, retry = L.http, L.retry

L.main(function(args)
  local url = args[1] or "https://api.github.com/repos/lua/lua"
  local repo = retry(function(attempt)
    L.log.info("próba %d: GET %s", attempt, url)
    return http.json(url, { timeout = 10, headers = { Accept = "application/vnd.github+json" } })
  end, { tries = 3, delay = 0.5, backoff = 2, retry_if = function(e) return L.errors.is(e, "http") and (e.curl_code or e.status >= 500) end })
  print(repo.full_name, repo.stargazers_count)

  -- pobranie pliku z weryfikacją sha256 (atomowo: .part -> rename)
  -- http.download(url, "/tmp/plik.tgz", { sha256 = "..." })
  print(L.hash.sha256("legendaryos"), L.base64.encode("legendaryos"))
end)
