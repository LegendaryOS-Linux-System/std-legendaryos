return function(H)
  local http = require("legendaryos.http")
  local proc = require("legendaryos.proc")
  local fs = require("legendaryos.fs")
  local hash = require("legendaryos.hash")
  local json = require("legendaryos.json")
  local test, eq = H.test, H.eq

  if not proc.which("curl") then
    print("  pominięto: brak curl w PATH")
    return
  end

  test("download z file:// (atomowo, z sumą sha256)", function()
    fs.with_tempdir(function(d)
      fs.write(d .. "/src.bin", "dane binarne\0\1\2")
      local sum = hash.file("sha256", d .. "/src.bin")
      eq(http.download("file://" .. d .. "/src.bin", d .. "/dst.bin", { sha256 = sum }), d .. "/dst.bin")
      eq(fs.read(d .. "/dst.bin"), "dane binarne\0\1\2")
      local e = H.raises(function() http.download("file://" .. d .. "/src.bin", d .. "/zly.bin", { sha256 = ("0"):rep(64) }) end, "http", "sha256")
      eq(e.actual, sum); eq(fs.exists(d .. "/zly.bin"), false)
      eq(#fs.glob(d .. "/*.part.*"), 0)
      H.raises(function() http.download("file://" .. d .. "/nie-ma", d .. "/x") end, "http")
    end)
  end)

  test("błąd połączenia niesie kod curl i nie ucieka jako status", function()
    local e = H.raises(function() http.get("http://127.0.0.1:1/", { timeout = 2 }) end, "http")
    eq(e.curl_code, 7); eq(e.method, "GET")
    H.raises(function() http.request("GET", "http://x", { curl = "curl-ktorego-nie-ma" }) end, "http", "brak polecenia")
  end)

  if not proc.which("python3") then
    print("  pominięto testy serwera: brak python3")
    return
  end

  local SERVER = [[
import http.server, json
class H(http.server.BaseHTTPRequestHandler):
    def _do(self):
        n = int(self.headers.get('Content-Length') or 0)
        body = self.rfile.read(n).decode()
        if self.path.startswith('/redirect'):
            self.send_response(302); self.send_header('Location', '/echo?from=redirect'); self.end_headers(); return
        if self.path.startswith('/missing'):
            self.send_response(404); self.send_header('Content-Length', '4'); self.end_headers(); self.wfile.write(b'nope'); return
        out = json.dumps({'method': self.command, 'path': self.path,
                          'headers': {k.lower(): v for k, v in self.headers.items()}, 'body': body}).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('X-Multi', 'a'); self.send_header('X-Multi', 'b')
        self.send_header('Content-Length', str(len(out)))
        self.end_headers()
        if self.command != 'HEAD':
            self.wfile.write(out)
    do_GET = do_POST = do_PUT = do_DELETE = do_PATCH = do_HEAD = _do
    def log_message(self, *a): pass
srv = http.server.HTTPServer(('127.0.0.1', 0), H)
print(srv.server_port, flush=True)
srv.serve_forever()
]]

  fs.with_tempdir(function(d)
    fs.write(d .. "/srv.py", SERVER)
    local srv = proc.spawn({ "python3", d .. "/srv.py" }, { stdout = "pipe", stdin = "null" })
    local port = tonumber(srv:lines()())
    local base = "http://127.0.0.1:" .. tostring(port)

    test("GET: status, nagłówki, json, query", function()
      local r = http.get(base .. "/echo", { query = { a = "1 2", b = "x" }, headers = { ["X-Custom"] = "tak" } })
      eq(r.status, 200); eq(r.ok, true); eq(r.method, "GET")
      eq(r:header("Content-Type"), "application/json"); eq(r:header("x-multi"), "a, b")
      local o = r:json()
      eq(o.method, "GET"); eq(o.path, "/echo?a=1%202&b=x"); eq(o.headers["x-custom"], "tak")
      H.truthy(o.headers["user-agent"]:find("legendaryos", 1, true), "user-agent")
      eq(http.json(base .. "/echo").method, "GET")
      eq(http.json(base .. "/echo").headers.accept, "application/json")
    end)

    test("POST/PUT/PATCH/DELETE: json, form, body, sekrety", function()
      local o = http.post(base .. "/p", { json = { a = { 1, 2 }, b = "ż" } }):json()
      eq(o.method, "POST"); eq(json.decode(o.body), { a = { 1, 2 }, b = "ż" }); eq(o.headers["content-type"], "application/json")
      o = http.post(base .. "/f", { form = { x = "a b", y = "1" } }):json()
      eq(o.body, "x=a%20b&y=1"); eq(o.headers["content-type"], "application/x-www-form-urlencoded")
      o = http.put(base .. "/r", { body = "surowe\0dane", headers = { ["Content-Type"] = "text/plain" } }):json()
      eq(o.method, "PUT"); eq(o.headers["content-type"], "text/plain")
      eq(http.patch(base .. "/r", { json = {} }):json().method, "PATCH"); eq(http.delete(base .. "/r"):json().method, "DELETE")
      o = http.get(base .. "/a", { bearer = "tajny-token" }):json()
      eq(o.headers.authorization, "Bearer tajny-token")
      o = http.get(base .. "/a", { basic = "user:pass" }):json()
      eq(o.headers.authorization, "Basic dXNlcjpwYXNz")
    end)

    test("sekrety nie trafiają do argv curl (widocznego w ps)", function()
      local seen
      local real = proc.run
      proc.run = function(argv, o)
        seen = table.concat(argv, " ")
        return real(argv, o)
      end
      local ok = pcall(http.get, base .. "/a", { bearer = "SEKRET123", basic = "u:SEKRET456" })
      proc.run = real
      eq(ok, true); eq(seen:find("SEKRET", 1, true), nil)
    end)

    test("HEAD, przekierowania, 404", function()
      local r = http.head(base .. "/x")
      eq(r.status, 200); eq(r.body, ""); eq(r:header("content-type"), "application/json")
      r = http.get(base .. "/redirect")
      eq(r.status, 200); eq(r.url, base .. "/echo?from=redirect"); eq(r:json().path, "/echo?from=redirect")
      eq(http.get(base .. "/redirect", { follow = false }).status, 302)
      local e = H.raises(function() http.get(base .. "/missing") end, "http", "HTTP 404")
      eq(e.status, 404); eq(e.response.body, "nope")
      r = http.get(base .. "/missing", { check = false })
      eq(r.status, 404); eq(r.ok, false); eq(r.body, "nope")
    end)

    test("output do pliku i download z serwera", function()
      http.get(base .. "/echo", { output = d .. "/o.json" })
      eq(json.decode(fs.read(d .. "/o.json")).method, "GET")
      local r = http.get(base .. "/echo", { output = d .. "/o2.json" })
      eq(r.body, nil); eq(r.path, d .. "/o2.json")
      http.download(base .. "/echo", d .. "/dl.json")
      eq(json.decode(fs.read(d .. "/dl.json")).path, "/echo")
    end)

    srv:kill("KILL")
    srv:wait({ check = false })
  end)
end
