return function(H)
  local sys = require("legendaryos.sys")
  local test, eq = H.test, H.eq

  test("uname, hostname, cpu_count, pid, uid", function()
    eq(sys.uname().sysname, "Linux"); eq(sys.hostname(), sys.uname().nodename)
    H.truthy(sys.cpu_count() >= 1, "cpu"); H.truthy(sys.pid() > 1, "pid")
    eq(sys.is_root(), sys.uid() == 0)
  end)

  test("użytkownicy i grupy", function()
    local u = sys.user(0)
    eq(u.name, "root"); eq(u.uid, 0); H.truthy(u.dir ~= "", "dir")
    eq(sys.user("root").uid, 0); eq(sys.user("nie-ma-takiego-xyz"), nil)
    eq(sys.group(0).name, "root"); eq(sys.group("root").gid, 0); eq(sys.group("nie-ma-takiej-xyz"), nil)
    eq(type(sys.group(0).members), "table")
    eq(sys.uid_of("root"), 0); eq(sys.uid_of(5), 5); eq(sys.gid_of("root"), 0)
    H.raises(function() sys.uid_of("nie-ma-takiego-xyz") end, "sys")
    eq(type(sys.whoami()), "string"); H.truthy(sys.home(), "home")
  end)

  test("uptime, loadavg, meminfo (/proc)", function()
    H.truthy(sys.uptime() > 0, "uptime")
    local l = sys.loadavg(); eq(#l, 3)
    local m = sys.meminfo(); H.truthy(m.total > 0 and m.available <= m.total, "mem")
  end)
end
