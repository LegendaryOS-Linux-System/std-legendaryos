return function(H)
  local toml = require("legendaryos.toml")
  local yaml = require("legendaryos.yaml")
  local ini = require("legendaryos.ini")
  local csv = require("legendaryos.csv")
  local json = require("legendaryos.json")
  local fs = require("legendaryos.fs")
  local test, eq = H.test, H.eq

  -- ------------------------------------------------------------ TOML
  test("toml: typy podstawowe, liczby, napisy", function()
    local t = toml.decode([=[
s = "a\tb\u0105"
lit = 'C:\path'
ml = """
Linia1
Linia2 \
   ciąg"""
mll = '''
surowy \n'''
i = 1_000
neg = -17
h = 0xFF
o = 0o17
b = 0b101
f = 3.14
e = 5e2
inf = inf
t = true
f2 = false
d = 1979-05-27T07:32:00Z
d2 = 1979-05-27 07:32:00
tm = 07:32:00
]=])
    eq(t.s, "a\tbą"); eq(t.lit, "C:\\path"); eq(t.ml, "Linia1\nLinia2 ciąg"); eq(t.mll, "surowy \\n")
    eq({ t.i, t.neg, t.h, t.o, t.b }, { 1000, -17, 255, 15, 5 })
    eq(math.type(t.i), "integer"); eq(math.type(t.f), "float"); eq(t.f, 3.14); eq(t.e, 500.0); eq(t.inf, math.huge)
    eq({ t.t, t.f2 }, { true, false })
    eq({ t.d, t.d2, t.tm }, { "1979-05-27T07:32:00Z", "1979-05-27 07:32:00", "07:32:00" })
  end)

  test("toml: tabele, tablice tabel, dotted keys, inline, tablice wieloliniowe", function()
    local t = toml.decode([=[
dotted.key.x = 1
inl = { a = 1, b = { c = "d" }, e.f = 2 }
a = [1, 2,
  3, # komentarz
]
mixed = [ [1, 2], ["a"] ]
[server]
host = "localhost"
[server.tls]
on = false
[[products]]
name = "A"
[[products]]
name = "B"
tags = ["x"]
[[products.parts]]
id = 1
]=])
    eq(t.dotted.key.x, 1); eq(t.inl, { a = 1, b = { c = "d" }, e = { f = 2 } }); eq(t.a, { 1, 2, 3 }); eq(t.mixed, { { 1, 2 }, { "a" } })
    eq(t.server.host, "localhost"); eq(t.server.tls.on, false)
    eq(#t.products, 2); eq(t.products[2].tags, { "x" }); eq(t.products[2].parts, { { id = 1 } })
  end)

  test("toml: błędy z numerem linii", function()
    local function bad(src, frag)
      local e = H.raises(function() toml.decode(src) end, "toml")
      H.truthy(e.message:find(frag, 1, true), e.message)
      return e
    end
    eq(bad("a = 1\na = 2", "powtórzony").line, 2)
    bad("a = ", "oczekiwano wartości"); bad("a = [1, 2", "tablicy"); bad('a = "x', "niezamknięty")
    bad("a = 1 b = 2", "końca linii"); bad("[t]\n[t]", "zdefiniowana ponownie"); bad("a = nope", "nieznana wartość")
    bad("a = 1\n[a]", "nie jest tabelą"); bad('a = "\\q"', "ucieczki"); bad("= 1", "klucza")
  end)

  test("toml: encode/decode round-trip i formatowanie", function()
    local src = { title = "x\n\"y\"", n = 5, f = 2.0, ok = true, list = { 1, 2 }, empty = toml.array({}),
      sub = { a = 1, deep = { b = "c" } }, items = { { name = "A" }, { name = "B", tags = { "t" } } }, ["klucz ze spacją"] = 1 }
    local text = toml.encode(src)
    H.truthy(text:find("f = 2.0", 1, true), text); H.truthy(text:find("[[items]]", 1, true), text)
    H.truthy(text:find('"klucz ze spacją" = 1', 1, true), text); H.truthy(text:find("empty = []", 1, true), text)
    eq(json.encode(toml.decode(text)), json.encode(src))
    eq(toml.encode({}), "\n")
    H.raises(function() toml.encode({ [1] = "a", b = 1, { 1 } }) end)
  end)

  test("toml: load/save", function()
    fs.with_tempdir(function(d)
      toml.save(d .. "/c.toml", { a = 1, t = { b = "x" } })
      eq(toml.load(d .. "/c.toml"), { a = 1, t = { b = "x" } })
    end)
  end)

  -- ------------------------------------------------------------ YAML
  test("yaml: skalary i typy", function()
    local y = yaml.decode([=[
s: tekst   # komentarz
q: "a: b # nie komentarz\n"
sq: 'it''s'
i: 42
neg: -7
hex: 0x1F
f: 0.5
e: 1e3
inf: .inf
t: true
f2: False
n: ~
n2:
v: 1.2.3
url: http://example.com:8080/x
date: 2024-02-29
yes: yes
]=])
    eq(y.s, "tekst"); eq(y.q, "a: b # nie komentarz\n"); eq(y.sq, "it's"); eq(y.i, 42); eq(y.neg, -7); eq(y.hex, 31)
    eq(y.f, 0.5); eq(y.e, 1000.0); eq(y.inf, math.huge); eq(y.t, true); eq(y.f2, false)
    eq(y.n, yaml.null); eq(y.n2, yaml.null); eq(y.v, "1.2.3"); eq(y.url, "http://example.com:8080/x"); eq(y.date, "2024-02-29")
    eq(y.yes, "yes")
    eq(yaml.decode("a: ~", { null_as_nil = true }), {})
  end)

  test("yaml: mapy, listy, zagnieżdżenia, flow", function()
    local y = yaml.decode([=[
list:
  - one
  - 2
  - key: v
    other: [1, 2, {a: b}]
  - - nested
    - seq
  -
    z: 1
same:
- x
- y
empty: []
emap: {}
map:
  deep:
    deeper: 1
flow: [a, "b, c", 'd']
fmap: {k: v, n: 2, list: [1, 2]}
multi: [1,
  2,
  3]
long: tekst który
  ciągnie się dalej
]=])
    eq(y.list, { "one", 2, { key = "v", other = { 1, 2, { a = "b" } } }, { "nested", "seq" }, { z = 1 } })
    eq(y.same, { "x", "y" }); eq(y.empty, {}); eq(y.emap, {}); eq(y.map.deep.deeper, 1)
    eq(y.flow, { "a", "b, c", "d" }); eq(y.fmap, { k = "v", n = 2, list = { 1, 2 } }); eq(y.multi, { 1, 2, 3 })
    eq(y.long, "tekst który ciągnie się dalej")
  end)

  test("yaml: bloki | i >, chomping", function()
    local y = yaml.decode([=[
lit: |
  linia 1
    wcięta
  linia 3

fold: >
  a
  b

  c
strip: |-
  x
keep: |+
  x

after: ok
list:
  - |
    w liście
  - end
]=])
    eq(y.lit, "linia 1\n  wcięta\nlinia 3\n"); eq(y.fold, "a b\nc\n"); eq(y.strip, "x"); eq(y.keep, "x\n\n"); eq(y.after, "ok")
    eq(y.list, { "w liście\n", "end" })
  end)

  test("yaml: dokumenty, scalar na najwyższym poziomie, puste", function()
    eq(yaml.decode_all("a: 1\n---\nb: 2\n---\n- x\n"), { { a = 1 }, { b = 2 }, { "x" } })
    eq(yaml.decode("---\na: 1\n...\n"), { a = 1 })
    eq(yaml.decode("42"), 42); eq(yaml.decode("- 1\n- 2"), { 1, 2 }); eq(yaml.decode("# tylko komentarz\n"), yaml.null)
  end)

  test("yaml: błędy", function()
    local function bad(src, frag)
      local e = H.raises(function() yaml.decode(src) end, "yaml")
      H.truthy(e.message:find(frag, 1, true), e.message)
    end
    bad("a: 1\na: 2", "powtórzony"); bad("a: &x 1", "kotwice"); bad("a: *x", "kotwice"); bad("a: !!str 1", "tagi")
    bad('a: "x', "niezamknięty"); bad("a: [1, 2", "flow"); bad("\ta: 1", "tabulator"); bad("a: {b: 1", "flow")
    bad("a:\n  b: 1\n c: 2", "wcięcie")
  end)

  test("yaml: encode i round-trip", function()
    local v = { name = "App", n = 5, f = 1.0, ok = true, none = yaml.null, empty = {}, list = { 1, "dwa", { k = "v", z = { 1, 2 } }, { "a", "b" } },
      ml = "a\nb\n", ml2 = "x\ny", spec = "a: b", hash = "x #y", num = "123", bool = "true", yn = "yes", space = " x", colon = "x:",
      dash = "- x", empty_str = "", ["klucz: dziwny"] = 1, nested = { deep = { deeper = "x" } }, uni = "zażółć" }
    local text = yaml.encode(v)
    local back = yaml.decode(text)
    for k, want in pairs(v) do
      if type(want) ~= "table" or want == yaml.null then eq(back[k], want, k) end
    end
    eq(back.list, v.list); eq(back.nested, v.nested); eq(back.empty, {})
    H.truthy(text:find("ml: |\n", 1, true), text); H.truthy(text:find("ml2: |-\n", 1, true), text)
    H.truthy(text:find('num: "123"', 1, true), text)
    eq(yaml.encode({ 1, 2 }), "- 1\n- 2\n"); eq(yaml.encode("x"), "x\n"); eq(yaml.encode({}), "[]\n")
    eq(yaml.decode(yaml.encode({ { a = 1, b = { 1 } }, { c = 2 } })), { { a = 1, b = { 1 } }, { c = 2 } })
  end)

  test("yaml: load/save", function()
    fs.with_tempdir(function(d)
      yaml.save(d .. "/c.yaml", { a = { 1, 2 }, b = "x" })
      eq(yaml.load(d .. "/c.yaml"), { a = { 1, 2 }, b = "x" })
    end)
  end)

  -- ------------------------------------------------------------ INI
  test("ini: sekcje, komentarze, typy, cudzysłowy", function()
    local t = ini.decode([=[
; komentarz
# inny
global = 1
[a]
x = hello # kom
y: "q;r"
z = true
w = 3.5
e =
p = 'sur\owy'
[b c]
k = v
]=])
    eq(t.global, 1); eq(t.a, { x = "hello", y = "q;r", z = true, w = 3.5, e = "", p = "sur\\owy" }); eq(t["b c"], { k = "v" })
    eq(ini.decode("a = 1\nb = x", { types = false }), { a = "1", b = "x" })
    eq(ini.decode("[s.t]\nk = 1", { nested = true }), { s = { t = { k = 1 } } })
    eq(ini.decode("k = a # nie\n", { inline_comments = false }), { k = "a # nie" })
    eq(ini.decode("flag\nk = 1", { bare = true }), { flag = true, k = 1 })
    eq(ini.decode("\n\n[x]\r\na = 1\r\n"), { x = { a = 1 } })
  end)

  test("ini: błędy i round-trip", function()
    local e = H.raises(function() ini.decode("ok = 1\nbez znaku równości") end, "ini")
    eq(e.line, 2)
    H.raises(function() ini.decode('a = "x') end, "ini")
    local src = { g = 1, sec = { a = "x y", b = true, c = "1;2", d = "", n = "123", s = " pad " }, other = { z = 2.5 } }
    eq(ini.decode(ini.encode(src)), src)
    fs.with_tempdir(function(d)
      ini.save(d .. "/c.ini", src)
      eq(ini.load(d .. "/c.ini"), src)
    end)
  end)

  -- ------------------------------------------------------------ CSV
  test("csv: cudzysłowy, przecinki, nowe linie w polach, CRLF, BOM", function()
    local rows = csv.decode('\239\187\191a,b,c\r\n1,"x,y",3\r\n"q""t","l1\nl2",\r\n\r\n4,5,6')
    eq(rows, { { "a", "b", "c" }, { "1", "x,y", "3" }, { 'q"t', "l1\nl2", "" }, { "4", "5", "6" } })
    eq(csv.decode("a,b\n"), { { "a", "b" } }); eq(csv.decode(""), {}); eq(csv.decode("a,\n,b"), { { "a", "" }, { "", "b" } })
    eq(csv.decode('"",x'), { { "", "x" } }); eq(csv.decode('""\nx', { skip_empty = true }), { { "" }, { "x" } })
    eq(csv.decode("a;b\n1;2", { sep = ";" }), { { "a", "b" }, { "1", "2" } }); eq(csv.decode("a\tb", { sep = "\t" }), { { "a", "b" } })
    eq(csv.decode("# c\na,b", { comment = "#" }), { { "a", "b" } }); eq(csv.decode(" a , b ", { trim = true }), { { "a", "b" } })
    local e = H.raises(function() csv.decode('a,"b') end, "csv"); eq(e.line, 1)
  end)

  test("csv: nagłówki, typy, rekordy", function()
    local recs, names = csv.decode("a,b,c\n1,x,true\n2.5,,false", { header = true, types = true })
    eq(names, { "a", "b", "c" }); eq(recs, { { a = 1, b = "x", c = true }, { a = 2.5, b = "", c = false } })
    eq(csv.decode("1,2", { header = { "x", "y" } }), { { x = "1", y = "2" } })
    eq(csv.decode('"1",2', { types = true }), { { "1", 2 } })
  end)

  test("csv: encode (cytowanie, rekordy, kolumny) i round-trip", function()
    eq(csv.encode({ { "a", "b,c", 'd"e', "f\ng", " h", 1, true } }), 'a,"b,c","d""e","f\ng"," h",1,true\n')
    eq(csv.encode({ { a = 1, b = "x" }, { a = 2, c = "z" } }), "a,b,c\n1,x,\n2,,z\n")
    eq(csv.encode({ { a = 1, b = 2 } }, { columns = { "b", "a" }, header = false, sep = ";", newline = "\r\n" }), "2;1\r\n")
    eq(csv.encode({}), "")
    local rows = { { "x", 'y"z', "a,b", "l1\nl2", "" }, { "1", "2", "3", "4", "5" } }
    eq(csv.decode(csv.encode(rows)), rows)
    fs.with_tempdir(function(d)
      csv.save(d .. "/t.csv", { { a = 1, b = "x" } })
      eq(csv.load(d .. "/t.csv", { header = true, types = true }), { { a = 1, b = "x" } })
    end)
  end)
end
