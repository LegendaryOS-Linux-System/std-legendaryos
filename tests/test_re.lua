return function(H)
  local re = require("legendaryos.re")
  local test, eq = H.test, H.eq

  test("test / find / captures", function()
    eq(re.test("abc123", "\\d+"), true); eq(re.test("abc", "\\d+"), false)
    eq({ re.find("xx abc yy", "a(b)c") }, { 4, 6, "b" })
    eq({ re.find("xx", "z") }, {})
    eq({ re.captures("k=v", "(\\w)=(\\w)") }, { "k", "v" })
    eq(re.captures("abc", "b"), "b")
    eq(re.captures("abc", "z"), nil)
    eq({ re.find("abab", "ab", 2) }, { 3, 4 })
    eq({ re.find("abab", "ab", -2) }, { 3, 4 })
  end)

  test("match zwraca tabelę z grupami nazwanymi i pozycjami", function()
    local m = re.match("data: 2024-02-29!", "(?P<y>\\d{4})-(?P<m>\\d\\d)-(\\d\\d)")
    eq(m[0], "2024-02-29"); eq(m[1], "2024"); eq(m[3], "29"); eq(m.named.y, "2024"); eq(m.named.m, "02")
    eq({ m.start, m.finish }, { 7, 16 })
    eq(re.match("ab", "(a)|(x)")[2], false)
    eq(re.match("ab", "z"), nil)
  end)

  test("flagi: i m s x U", function()
    eq(re.test("ABC", "abc", "i"), true); eq(re.test("ABC", "abc"), false)
    eq(#re.find_all("a\nb\nc", "^\\w$", nil, "m"), 3)
    eq(re.test("a\nb", "a.b", "s"), true); eq(re.test("a\nb", "a.b"), false)
    eq(re.test("ab", "a b # komentarz", "x"), true)
    eq(re.match("aaa", "a+?").start, 1); eq(re.match("aaa", "a+", 1, "U")[0], "a")
    local e = H.raises(function() re.compile("a", "Q") end, "regex")
  end)

  test("błędny wzorzec = błąd regex z wzorcem", function()
    local e = H.raises(function() re.compile("(") end, "regex", "niepoprawne")
    eq(e.pattern, "(")
  end)

  test("gmatch, iter, find_all z limitem", function()
    local got = {}
    for k, v in re.gmatch("a=1, b=2", "(\\w)=(\\d)") do got[#got + 1] = k .. v end
    eq(got, { "a1", "b2" })
    local words = {}
    for w in re.gmatch("jeden dwa trzy", "\\w+") do words[#words + 1] = w end
    eq(words, { "jeden", "dwa", "trzy" })
    local pos = {}
    for m in re.compile("\\d+"):iter("1 22 333") do pos[#pos + 1] = m.start end
    eq(pos, { 1, 3, 6 })
    eq(#re.find_all("1 2 3 4", "\\d", 2), 2)
  end)

  test("gsub: napis ($1, ${nazwa}), funkcja, tablica, limit, literal", function()
    eq({ re.gsub("hello world", "(\\w+) (\\w+)", "$2 $1") }, { "world hello", 1 })
    eq({ re.gsub("2024-02-29", "(?P<y>\\d+)-(?P<m>\\d+)-(?P<d>\\d+)", "${d}.${m}.${y}") }, { "29.02.2024", 1 })
    eq({ re.gsub("a1b22", "\\d+", function(m) return "<" .. m[0] .. ">" end) }, { "a<1>b<22>", 2 })
    eq({ re.gsub("a b c", "\\w", function(m) if m[0] == "b" then return false end return m[0]:upper() end) }, { "A b C", 3 })
    eq({ re.gsub("x y", "\\w", { x = "1" }) }, { "1 y", 2 })
    eq({ re.gsub("aaa", "a", "b", 2) }, { "bba", 2 })
    eq({ re.compile("a.a"):gsub("xa.ax", "$0$0", nil, { literal = true }) }, { "x$0$0x", 1 })
    eq({ re.compile("\\."):gsub("a.b", "$1", nil, { literal = true }) }, { "a$1b", 1 })
    eq(re.gsub("", "x*", "-"), "-")
    eq(re.gsub("żółw", "ó", "o"), "żołw")
    H.raises(function() re.gsub("a", "a", 5) end, "regex")
  end)

  test("split, escape, cache", function()
    eq(re.split("a , b,c", "\\s*,\\s*"), { "a", "b", "c" })
    eq(re.split("a1b2c3", "\\d", 2), { "a", "b2c3" })
    eq(re.test("a.b*c", re.escape("a.b*c")), true)
    eq(re.test("axb", re.escape("a.b")), false)
    eq(re.compile("x"), re.compile("x"))
    eq(re.compile("x", "i") ~= re.compile("x"), true)
    eq(tostring(re.compile("x", "i")), "/x/i")
  end)

  test("bajty niebędące UTF-8 i NUL w napisie nie psują dopasowania", function()
    eq(re.test("a\255b", "(?-u)a\\xffb"), true)
    eq(re.find("a\0b", "b"), 3)
  end)

  test("text.grep z regex", function()
    local text = require("legendaryos.text")
    eq(text.grep("a1\nb2\nA3", "^a\\d", { regex = true, flags = "i" }), { "a1", "A3" })
    eq(text.grep("a1\nb2", "\\d", { regex = true, invert = true }), {})
    eq(text.grep("x.y\nxzy", "x.y", { plain = true }), { "x.y" })
  end)
end
