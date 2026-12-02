local errors = require("legendaryos.errors")

local M = {}

--- encode(s, {plus=false, keep=""}) -> kodowanie procentowe (RFC 3986; keep = dodatkowe znaki do zostawienia, np. "/")
function M.encode(s, opts)
  opts = opts or {}
  local keep = opts.keep or ""
  return (tostring(s):gsub("[^%w%-%._~]", function(c)
    if keep:find(c, 1, true) then
      return c
    end
    if c == " " and opts.plus then
      return "+"
    end
    return string.format("%%%02X", c:byte())
  end))
end

--- decode(s, {plus=false}) ; plus=true zamienia '+' na spację (formularze, query)
function M.decode(s, opts)
  if opts and opts.plus then
    s = s:gsub("%+", " ")
  end
  return (s:gsub("%%(%x%x)", function(h)
    return string.char(tonumber(h, 16))
  end))
end

--- query_parse("a=1&b=x%20y&a=2") -> {a = "2", b = "x y"}, lista_par {{"a","1"}, {"b","x y"}, {"a","2"}}
function M.query_parse(q)
  local map, list = {}, {}
  q = (q or ""):gsub("^%?", "")
  for pair in q:gmatch("[^&;]+") do
    local k, v = pair:match("^([^=]*)=?(.*)$")
    k, v = M.decode(k, { plus = true }), M.decode(v, { plus = true })
    list[#list + 1] = { k, v }
    map[k] = v
  end
  return map, list
end

--- query_build({a = 1, b = {"x", "y"}}) albo lista par {{"a","1"},{"a","2"}} -> "a=1&b=x&b=y" (klucze posortowane)
function M.query_build(t)
  local parts = {}
  local function add(k, v)
    if v ~= nil and v ~= false then
      parts[#parts + 1] = M.encode(k) .. "=" .. M.encode(v == true and "true" or tostring(v))
    end
  end
  if t[1] ~= nil and type(t[1]) == "table" then
    for _, kv in ipairs(t) do
      add(kv[1], kv[2])
    end
  else
    local keys = {}
    for k in pairs(t) do
      keys[#keys + 1] = k
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(keys) do
      local v = t[k]
      if type(v) == "table" then
        for _, x in ipairs(v) do
          add(tostring(k), x)
        end
      else
        add(tostring(k), v)
      end
    end
  end
  return table.concat(parts, "&")
end

--- parse(url) -> {scheme, user, password, host, port, path, query, fragment, params}
function M.parse(u)
  local r = {}
  local rest = u
  local frag
  rest, frag = rest:match("^([^#]*)#?(.*)$")
  r.fragment = frag ~= "" and frag or nil
  local q
  rest, q = rest:match("^([^?]*)%??(.*)$")
  r.query = q ~= "" and q or nil
  local scheme, after = rest:match("^(%a[%w+.-]*):(.*)$")
  if scheme and not after:match("^%d+$") then
    r.scheme = scheme:lower()
    rest = after
  end
  if rest:sub(1, 2) == "//" then
    local auth, tail = rest:match("^//([^/]*)(.*)$")
    rest = tail
    local userinfo, hostport = auth:match("^(.*)@(.*)$")
    if userinfo then
      local user, pass = userinfo:match("^([^:]*):?(.*)$")
      r.user = M.decode(user)
      r.password = pass ~= "" and M.decode(pass) or nil
    else
      hostport = auth
    end
    local host, port = hostport:match("^(%[.-%]):?(%d*)$")
    if not host then
      host, port = hostport:match("^([^:]*):?(%d*)$")
    end
    r.host = host ~= "" and host or nil
    r.port = port ~= "" and tonumber(port) or nil
  end
  r.path = rest
  r.params = M.query_parse(r.query)
  return r
end

--- build(części) -> napis; używa `params` jeśli brak `query`
function M.build(p)
  local out = {}
  if p.scheme then
    out[#out + 1] = p.scheme .. ":"
  end
  if p.host then
    out[#out + 1] = "//"
    if p.user then
      out[#out + 1] = M.encode(p.user) .. (p.password and (":" .. M.encode(p.password)) or "") .. "@"
    end
    out[#out + 1] = p.host .. (p.port and (":" .. p.port) or "")
  end
  local path = p.path or ""
  if p.host and path ~= "" and path:sub(1, 1) ~= "/" then
    path = "/" .. path
  end
  out[#out + 1] = path
  local q = p.query or (p.params and next(p.params) and M.query_build(p.params)) or nil
  if q and q ~= "" then
    out[#out + 1] = "?" .. q
  end
  if p.fragment then
    out[#out + 1] = "#" .. p.fragment
  end
  return table.concat(out)
end

local function remove_dots(path)
  local out = {}
  for seg in (path .. "/"):gmatch("([^/]*)/") do
    if seg == ".." then
      if #out > 1 or (#out == 1 and out[1] ~= "") then
        out[#out] = nil
      end
    elseif seg ~= "." then
      out[#out + 1] = seg
    end
  end
  local res = table.concat(out, "/")
  if path:match("/%.%.?$") then
    res = res .. "/"
  end
  return res
end

--- join(baza, odnośnik) -> bezwzględny URL (RFC 3986): join("http://a/b/c", "../d?x=1") == "http://a/d?x=1"
function M.join(base, ref)
  local r = M.parse(ref)
  if r.scheme then
    r.path = remove_dots(r.path)
    return M.build(r)
  end
  local b = M.parse(base)
  if not b.scheme then
    errors.throw("url", "join: baza musi być bezwzględnym URL-em: " .. base, { base = base })
  end
  if r.host then
    r.scheme = b.scheme
    r.path = remove_dots(r.path)
    return M.build(r)
  end
  local out = { scheme = b.scheme, user = b.user, password = b.password, host = b.host, port = b.port }
  if r.path == "" then
    out.path = b.path
    out.query = r.query or b.query
  else
    if r.path:sub(1, 1) == "/" then
      out.path = remove_dots(r.path)
    else
      local dir = b.path:match("^(.*/)") or (b.host and "/" or "")
      out.path = remove_dots(dir .. r.path)
    end
    out.query = r.query
  end
  out.fragment = r.fragment
  return M.build(out)
end

return M
