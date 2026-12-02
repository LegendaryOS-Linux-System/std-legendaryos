local errors = require("legendaryos.errors")
local fs = require("legendaryos.fs")
local proc = require("legendaryos.proc")
local json = require("legendaryos.json")
local url = require("legendaryos.url")
local base64 = require("legendaryos.base64")

--- Klient HTTP(S) jako cienka nakładka na `curl` (bez shella; nagłówki z sekretami nie trafiają do argv).
-- Wymaga `curl` >= 7.55 w PATH.
local M = {}

local Response = {}
Response.__index = Response
Response.__tostring = function(r)
  return r.body or ""
end

function Response:text()
  return self.body or ""
end

--- Zdekodowane ciało JSON (błąd "json" przy złym ciele).
function Response:json()
  return json.decode(self.body or "")
end

--- header("Content-Type") -> wartość (bez rozróżniania wielkości liter) | nil
function Response:header(name)
  return self.headers[name:lower()]
end

local function parse_headers(raw)
  -- przy przekierowaniach plik zawiera kilka bloków; interesuje nas ostatni
  local blocks = {}
  for block in (raw:gsub("\r\n", "\n") .. "\n\n"):gmatch("(.-)\n\n") do
    if block:match("^HTTP/") then
      blocks[#blocks + 1] = block
    end
  end
  local last = blocks[#blocks] or ""
  local headers, list = {}, {}
  local first = true
  for line in (last .. "\n"):gmatch("(.-)\n") do
    if first then
      first = false
    else
      local k, v = line:match("^([^:]+):%s*(.-)%s*$")
      if k then
        k = k:lower()
        list[#list + 1] = { k, v }
        headers[k] = headers[k] and (headers[k] .. ", " .. v) or v
      end
    end
  end
  return headers, list
end

local function build_headers_file(opts, body_kind)
  local h = {}
  local seen = {}
  for k, v in pairs(opts.headers or {}) do
    h[#h + 1] = k .. ": " .. tostring(v)
    seen[k:lower()] = true
  end
  if opts.bearer then
    h[#h + 1] = "Authorization: Bearer " .. opts.bearer
    seen.authorization = true
  end
  if opts.basic then
    h[#h + 1] = "Authorization: Basic " .. base64.encode(opts.basic)
    seen.authorization = true
  end
  if body_kind == "json" and not seen["content-type"] then
    h[#h + 1] = "Content-Type: application/json"
  elseif body_kind == "form" and not seen["content-type"] then
    h[#h + 1] = "Content-Type: application/x-www-form-urlencoded"
  end
  if not seen["accept"] and opts.json_response then
    h[#h + 1] = "Accept: application/json"
  end
  if not seen["user-agent"] then
    h[#h + 1] = "User-Agent: " .. (opts.user_agent or "legendaryos")
  end
  for _, line in ipairs(h) do
    if line:find("[\r\n]", 1) and line:find("[\r\n]", 1) < #line then
      errors.throw("http", "nagłówek zawiera znak nowej linii: " .. line:sub(1, 40))
    end
  end
  return table.concat(h, "\n") .. "\n"
end

--- request(metoda, url, opts) -> Response {status, ok, url, headers, raw_headers, body, time, method}
-- opts: headers={}, query={}, body="...", json=tabela, form={}, files={pole=sciezka}, bearer, basic="user:pass",
--       timeout (całość, s), connect_timeout, follow=true, max_redirects=10, insecure, retries, retry_delay,
--       output=plik (ciało zapisz do pliku, body=nil), check=true (błąd "http" dla statusu >= 400),
--       compressed=true, proxy, user_agent, curl="curl"
function M.request(method, u, opts)
  opts = opts or {}
  method = method:upper()
  local curl = opts.curl or "curl"
  if not proc.which(curl) then
    errors.throw("http", "brak polecenia '" .. curl .. "' w PATH (wymagane przez legendaryos.http)", { url = u })
  end
  if opts.query and next(opts.query) ~= nil then
    u = u .. (u:find("?", 1, true) and "&" or "?") .. url.query_build(opts.query)
  end
  return fs.with_tempdir(function(tmp)
    local hdr_out = tmp .. "/resp-headers"
    local body_out = opts.output or (tmp .. "/resp-body")
    local argv = {
      curl, "-sS", "--globoff", "-D", hdr_out, "-o", body_out,
      "-w", "%{url_effective}\n%{http_code}\n%{time_total}",
    }
    local function add(...)
      for _, a in ipairs({ ... }) do
        argv[#argv + 1] = tostring(a)
      end
    end
    if method == "HEAD" then
      add("-I")
    else
      add("-X", method)
    end
    if opts.follow ~= false then
      add("-L", "--max-redirs", opts.max_redirects or 10)
    end
    if opts.compressed ~= false then add("--compressed") end
    if opts.timeout then add("--max-time", opts.timeout) end
    if opts.connect_timeout then add("--connect-timeout", opts.connect_timeout) end
    if opts.retries then add("--retry", opts.retries, "--retry-delay", opts.retry_delay or 1) end
    if opts.insecure then add("-k") end
    if opts.proxy then add("-x", opts.proxy) end

    local body_kind
    if opts.json ~= nil then
      fs.write(tmp .. "/req-body", json.encode(opts.json))
      add("--data-binary", "@" .. tmp .. "/req-body")
      body_kind = "json"
    elseif opts.files then
      for k, v in pairs(opts.form or {}) do
        add("--form-string", k .. "=" .. tostring(v))
      end
      for k, p in pairs(opts.files) do
        add("-F", k .. "=@" .. p)
      end
    elseif opts.form then
      fs.write(tmp .. "/req-body", url.query_build(opts.form))
      add("--data-binary", "@" .. tmp .. "/req-body")
      body_kind = "form"
    elseif opts.body ~= nil then
      fs.write(tmp .. "/req-body", opts.body)
      add("--data-binary", "@" .. tmp .. "/req-body")
    end

    local hfile = tmp .. "/req-headers"
    fs.write(hfile, build_headers_file(opts, body_kind))
    fs.chmod(hfile, "600")
    add("-H", "@" .. hfile, "--url", u)

    local r = proc.run(argv, { capture = true, check = false, stdin = "null" })
    if r.code ~= 0 then
      errors.throw("http", ("curl: %s (kod %d): %s %s"):format(r.err:gsub("%s+$", ""), r.code, method, u), {
        url = u, method = method, curl_code = r.code,
      })
    end
    local eff, status, total = r.out:match("^(.-)\n(%d+)\n([%d%.]+)$")
    local raw_headers = fs.try_stat(hdr_out) and fs.read(hdr_out) or ""
    local headers, list = parse_headers(raw_headers)
    local resp = setmetatable({
      status = tonumber(status) or 0,
      url = eff or u,
      headers = headers,
      raw_headers = list,
      time = tonumber(total),
      method = method,
    }, Response)
    resp.ok = resp.status >= 200 and resp.status < 400
    if opts.output then
      resp.path = opts.output
    elseif method ~= "HEAD" and fs.try_stat(body_out) then
      resp.body = fs.read(body_out)
    else
      resp.body = ""
    end
    if opts.check ~= false and resp.status >= 400 then
      local snippet = resp.body and resp.body:sub(1, 300) or ""
      errors.throw("http", ("HTTP %d dla %s %s%s"):format(resp.status, method, u, snippet ~= "" and ("\n" .. snippet) or ""), {
        status = resp.status, url = u, method = method, response = resp,
      })
    end
    return resp
  end)
end

for _, m in ipairs({ "get", "post", "put", "patch", "delete", "head" }) do
  M[m] = function(u, opts)
    return M.request(m, u, opts)
  end
end

--- json(url, opts) -> zdekodowane ciało odpowiedzi GET (z Accept: application/json)
function M.json(u, opts)
  opts = setmetatable({ json_response = true }, { __index = opts })
  return M.get(u, opts):json()
end

--- download(url, cel, {sha256=hex, ...opts}) -> cel. Atomowo: pobiera do pliku tymczasowego i dopiero potem podmienia.
function M.download(u, dest, opts)
  opts = opts or {}
  local part = dest .. ".part." .. tostring(require("legendaryos.core").getpid())
  local o = setmetatable({ output = part }, { __index = opts })
  local ok, err = pcall(M.get, u, o)
  if not ok then
    pcall(fs.rm, part)
    error(err, 0)
  end
  if opts.sha256 then
    local got = require("legendaryos.hash").file("sha256", part)
    if not require("legendaryos.hash").equal(got, opts.sha256) then
      pcall(fs.rm, part)
      errors.throw("http", ("suma kontrolna sha256 się nie zgadza dla %s (oczekiwano %s, jest %s)"):format(u, opts.sha256, got), {
        url = u, expected = opts.sha256, actual = got,
      })
    end
  end
  fs.mv(part, dest)
  return dest
end

M.Response = Response
return M
