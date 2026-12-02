return function(H)
  local hash = require("legendaryos.hash")
  local b64 = require("legendaryos.base64")
  local hex = require("legendaryos.hex")
  local url = require("legendaryos.url")
  local fs = require("legendaryos.fs")
  local test, eq = H.test, H.eq

  test("skróty: znane wektory", function()
    eq(hash.md5("abc"), "900150983cd24fb0d6963f7d28e17f72")
    eq(hash.sha1("abc"), "a9993e364706816aba3e25717850c26c9cd0d89d")
    eq(hash.sha256(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    eq(hash.sha256("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    eq(#hash.sha384("x", true), 48); eq(#hash.sha512("x", true), 64)
    eq(hash.digest("sha256", "abc"), hash.sha256("abc"))
    H.raises(function() hash.digest("crc99", "x") end, "hash", "crc99")
  end)

  test("plik, hasher inkrementalny, verify", function()
    fs.with_tempdir(function(d)
      fs.write(d .. "/f", "abc")
      eq(hash.file("sha256", d .. "/f"), hash.sha256("abc"))
      eq(hash.verify("sha256", d .. "/f", hash.sha256("abc"):upper()), true)
      eq(hash.verify("sha256", d .. "/f", ("0"):rep(64)), false)
      H.raises(function() hash.file("sha256", d .. "/brak") end, "hash")
      local h = hash.hasher("md5"):update("a"):update("bc")
      eq(h:finish(), hash.md5("abc"))
      H.raises(function() h:finish() end)
      -- duży plik (kilka buforów)
      local big = ("x"):rep(300000)
      fs.write(d .. "/big", big)
      eq(hash.file("sha1", d .. "/big"), hash.sha1(big))
    end)
  end)

  test("hmac (RFC 4231 / klasyczne wektory)", function()
    eq(hash.hmac("sha256", "key", "The quick brown fox jumps over the lazy dog"),
      "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8")
    eq(hash.hmac("md5", "key", "The quick brown fox jumps over the lazy dog"), "80070713463e7749b90c2dc24911e275")
    eq(hash.hmac("sha1", "key", "The quick brown fox jumps over the lazy dog"), "de7c9b85b8b78aa6bc8a7a36f70a90701c9db4d9")
    eq(hash.hmac("sha256", ("k"):rep(100), "x"), hash.hmac("sha256", hash.sha256(("k"):rep(100), true), "x"))
    H.raises(function() hash.hmac("zly", "k", "d") end, "hash")
  end)

  test("equal w stałym czasie, parse_sums", function()
    eq(hash.equal("ABC", "abc"), true); eq(hash.equal("abc", "abd"), false); eq(hash.equal("a", "ab"), false)
    eq(hash.parse_sums("AB12  plik.txt\ncd34 *bin.dat\n\nśmieci"), {
      { hash = "ab12", name = "plik.txt" }, { hash = "cd34", name = "bin.dat" } })
  end)

  test("base64: standard, url-safe, padding, białe znaki", function()
    eq(b64.encode(""), ""); eq(b64.encode("f"), "Zg=="); eq(b64.encode("fo"), "Zm8="); eq(b64.encode("foo"), "Zm9v")
    eq(b64.encode("foobar"), "Zm9vYmFy")
    eq(b64.encode("\255\254\253"), "//79"); eq(b64.encode("\255\254", { url = true }), "__4")
    eq(b64.encode("\255\254", { url = true, pad = true }), "__4=")
    eq(b64.decode("Zm9vYmFy"), "foobar"); eq(b64.decode("Zg"), "f"); eq(b64.decode("Zg=="), "f")
    eq(b64.decode("Zm9v\nYmFy "), "foobar"); eq(b64.decode("__4"), "\255\254")
    local all = {}
    for i = 0, 255 do all[#all + 1] = string.char(i) end
    local s = table.concat(all)
    eq(b64.decode(b64.encode(s)), s); eq(b64.decode(b64.encode(s, { url = true })), s)
    H.raises(function() b64.decode("a$b=") end, "base64")
    H.raises(function() b64.decode("abcde") end, "base64")
  end)

  test("hex", function()
    eq(hex.encode("\1\2\255"), "0102ff"); eq(hex.encode("\1\2\255", { upper = true, sep = ":" }), "01:02:FF")
    eq(hex.decode("01:02 ff"), "\1\2\255"); eq(hex.decode(""), "")
    H.raises(function() hex.decode("abc") end, "hex"); H.raises(function() hex.decode("zz") end, "hex")
  end)

  test("url: encode/decode", function()
    eq(url.encode("a b/ć?&=~-._"), "a%20b%2F%C4%87%3F%26%3D~-._")
    eq(url.encode("a b/c", { keep = "/" }), "a%20b/c"); eq(url.encode("a b", { plus = true }), "a+b")
    eq(url.decode("a%20b%2Fc+d"), "a b/c+d"); eq(url.decode("a+b", { plus = true }), "a b")
    eq(url.decode(url.encode("zażółć gęślą jaźń")), "zażółć gęślą jaźń")
  end)

  test("url: query_parse / query_build", function()
    local m, list = url.query_parse("?a=1&b=x%20y&a=2&flag")
    eq(m, { a = "2", b = "x y", flag = "" }); eq(#list, 4); eq(list[3], { "a", "2" })
    eq(url.query_build({ b = "x y", a = 1 }), "a=1&b=x%20y")
    eq(url.query_build({ t = { "x", "y" }, ok = true, skip = false }), "ok=true&t=x&t=y")
    eq(url.query_build({ { "a", "1" }, { "a", "2" } }), "a=1&a=2")
  end)

  test("url: parse / build / join", function()
    local p = url.parse("https://u:p%40ss@Example.com:8080/a/b?x=1&y=2#frag")
    eq({ p.scheme, p.user, p.password, p.host, p.port, p.path, p.query, p.fragment }, { "https", "u", "p@ss", "Example.com", 8080, "/a/b", "x=1&y=2", "frag" })
    eq(p.params, { x = "1", y = "2" })
    eq(url.build({ scheme = "http", host = "h.com", path = "a", params = { q = "a b" } }), "http://h.com/a?q=a%20b")
    eq(url.build(url.parse("https://h.com:8080/a?x=1#f")), "https://h.com:8080/a?x=1#f")
    eq(url.parse("mailto:ktos@x.pl").path, "ktos@x.pl"); eq(url.parse("/tylko/sciezka?q=1").host, nil)
    eq(url.parse("http://[::1]:80/x").host, "[::1]"); eq(url.parse("http://[::1]:80/x").port, 80)
    local base = "http://a/b/c/d;p?q"
    for ref, want in pairs({ ["g"] = "http://a/b/c/g", ["./g"] = "http://a/b/c/g", ["/g"] = "http://a/g", ["//g"] = "http://g",
      ["?y"] = "http://a/b/c/d;p?y", ["../g"] = "http://a/b/g", ["../../g"] = "http://a/g", ["g?y"] = "http://a/b/c/g?y",
      ["#s"] = "http://a/b/c/d;p?q#s", ["https://x.org/y"] = "https://x.org/y" }) do
      eq(url.join(base, ref), want)
    end
    H.raises(function() url.join("/rel", "x") end, "url")
  end)
end
