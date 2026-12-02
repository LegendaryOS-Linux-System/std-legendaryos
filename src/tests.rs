use crate::init;
use mlua::prelude::*;

fn lua() -> Lua {
    let lua = Lua::new();
    let core = init(&lua).expect("init");
    lua.globals().set("core", core).unwrap();
    lua
}

fn eval<T: FromLuaMulti>(code: &str) -> T {
    lua()
        .load(code)
        .eval::<T>()
        .unwrap_or_else(|e| panic!("błąd Lua: {e}\n{code}"))
}

#[test]
fn hash_znane_wektory() {
    assert_eq!(
        eval::<String>(r#"return core.hash("md5", "abc")"#),
        "900150983cd24fb0d6963f7d28e17f72"
    );
    assert_eq!(
        eval::<String>(r#"return core.hash("sha1", "abc")"#),
        "a9993e364706816aba3e25717850c26c9cd0d89d"
    );
    assert_eq!(
        eval::<String>(r#"return core.hash("sha256", "abc")"#),
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    );
    assert_eq!(
        eval::<usize>(r#"return #core.hash("sha512", "", true)"#),
        64
    );
}

#[test]
fn hash_inkrementalny_rowna_sie_jednorazowemu() {
    let ok: bool = eval(
        r#"local h = core.hasher("sha256"); h:update("a"); h:update("bc")
           return h:finish() == core.hash("sha256", "abc")"#,
    );
    assert!(ok);
}

#[test]
fn hash_nieznany_algorytm() {
    let (v, msg): (Option<String>, Option<String>) = eval(r#"return core.hash("crc99", "x")"#);
    assert!(v.is_none());
    assert!(msg.unwrap().contains("crc99"));
}

#[test]
fn regex_grupy_nazwane_i_zamiana() {
    let r: (String, String, i64) = eval(
        r#"local re = core.regex_new("(?P<k>\\w+)=(\\d+)")
           local m = re:exec("x a=12 b=7")
           local s, n = re:replace("a=1 b=2", "$2:$1", 0)
           return m.named.k .. m[2], s, n"#,
    );
    assert_eq!(r.0, "a12");
    assert_eq!(r.1, "1:a 2:b");
    assert_eq!(r.2, 2);
}

#[test]
fn regex_find_all_split_i_flagi() {
    let n: usize = eval(r#"return #core.regex_new("\\d+"):find_all("1 22 333")"#);
    assert_eq!(n, 3);
    let parts: usize = eval(r#"return #core.regex_new("\\s*,\\s*"):split("a , b,c")"#);
    assert_eq!(parts, 3);
    assert!(eval::<bool>(
        r#"return core.regex_new("abc", "i"):is_match("xxABCxx")"#
    ));
    let (v, msg): (Option<LuaValue>, Option<String>) = eval(r#"return core.regex_new("(", "")"#);
    assert!(v.is_none());
    assert!(msg.is_some());
}

#[test]
fn czas_strftime_i_strptime_utc() {
    assert_eq!(
        eval::<String>(r#"return core.strftime("%Y-%m-%d %H:%M:%S", 0, true)"#),
        "1970-01-01 00:00:00"
    );
    let (ts, rest): (i64, String) =
        eval(r#"return core.strptime("2024-02-29 12:30:45", "%Y-%m-%d %H:%M:%S", true)"#);
    assert_eq!(ts, 1709209845);
    assert_eq!(rest, "0");
}

#[test]
fn czas_make_normalizuje() {
    // miesiąc 13 = styczeń następnego roku
    let ts: i64 = eval(r#"return core.time_make({year=2023, month=13, day=1}, true)"#);
    let ts2: i64 = eval(r#"return core.time_make({year=2024, month=1, day=1}, true)"#);
    assert_eq!(ts, ts2);
}

#[test]
fn czas_strefa_z_tz() {
    // POSIX TZ bez potrzeby tzdata: JST = UTC+9
    let s: String = eval(
        r#"core.setenv("TZ", "JST-9")
           local h = core.strftime("%H", 0, false)
           core.unsetenv("TZ")
           return h"#,
    );
    assert_eq!(s, "09");
}

#[test]
fn czas_strptime_uwzglednia_offset_z() {
    let ts: i64 =
        eval(r#"return (core.strptime("2024-02-29 12:30:45 +0100", "%Y-%m-%d %H:%M:%S %z"))"#);
    assert_eq!(ts, 1709206245);
}

#[test]
fn statvfs_i_uzytkownicy() {
    assert!(eval::<i64>(r#"return core.statvfs("/").blocks"#) > 0);
    assert_eq!(eval::<String>(r#"return core.getpw(0).name"#), "root");
    assert_eq!(eval::<String>(r#"return core.getgr(0).name"#), "root");
    assert_eq!(eval::<i64>(r#"return core.getpw("root").uid"#), 0);
    let (v, m): (Option<LuaValue>, Option<String>) =
        eval(r#"return core.getpw("nie-ma-takiego-usera-xyz")"#);
    assert!(v.is_none() && m.is_none());
    assert_eq!(eval::<String>(r#"return core.uname().sysname"#), "Linux");
    assert!(eval::<i64>(r#"return core.ncpu()"#) >= 1);
}

#[test]
fn exec_timeout_zabija_grupe() {
    let t0 = std::time::Instant::now();
    let r: (bool, bool) = eval(
        r#"local res = core.exec({ { argv = { "sh", "-c", "sleep 30 & sleep 30" } } },
                                 { timeout = 0.3, kill_after = 0.5, stdout = "pipe" })
           return res.timed_out, res.stages[1].signal ~= nil"#,
    );
    assert!(r.0, "timed_out");
    assert!(r.1, "etap zabity sygnałem");
    assert!(t0.elapsed().as_secs() < 10, "timeout nie zadziałał");
}

#[test]
fn exec_bez_timeoutu_dziala_jak_dawniej() {
    let r: (String, bool) = eval(
        r#"local res = core.exec({ { argv = { "echo", "hej" } } }, { stdout = "pipe" })
           return res.out, res.timed_out"#,
    );
    assert_eq!(r.0, "hej\n");
    assert!(!r.1);
}

#[test]
fn poll_widzi_dane_ze_stdout() {
    let ok: bool = eval(
        r#"local h = core.spawn({ argv = { "sh", "-c", "sleep 0.1; echo x" } }, { stdout = "pipe" })
           local ready = core.poll({ { h, "out" } }, 5)
           local d = h:read(10)
           h:wait()
           return #ready == 1 and d == "x\n""#,
    );
    assert!(ok);
}

#[test]
fn flock_wylacznosc() {
    let ok: bool = eval(
        r#"local p = os.tmpname()
           local a = assert(core.flock(p, { nonblock = true }))
           local b, msg, errno = core.flock(p, { nonblock = true })
           a:unlock()
           local c = core.flock(p, { nonblock = true })
           os.remove(p)
           return b == nil and errno == 11 and c ~= nil"#,
    );
    assert!(ok);
}

#[test]
fn inotify_widzi_nowy_plik() {
    let ok: bool = eval(
        r#"local dir = os.tmpname(); os.remove(dir); assert(core.mkdir(dir))
           local w = assert(core.inotify_new())
           assert(w:add(dir, core.inotify_events.create))
           local f = io.open(dir .. "/nowy.txt", "w"); f:close()
           local evs = w:read(2)
           os.remove(dir .. "/nowy.txt"); core.rmdir(dir)
           return #evs >= 1 and evs[1].name == "nowy.txt""#,
    );
    assert!(ok);
}

#[test]
fn pty_echo() {
    let ok: bool = eval(
        r#"local p = assert(core.pty_spawn({ argv = { "sh", "-c", "tty >/dev/null && echo pty-ok" } }))
           local buf = ""
           while true do
             local d = p:read(256, 5)
             if d == nil or d == false then break end
             buf = buf .. d
           end
           p:wait()
           return buf:find("pty-ok", 1, true) ~= nil"#,
    );
    assert!(ok);
}

#[test]
fn mkfifo_i_chown() {
    let ok: bool = eval(
        r#"local p = os.tmpname(); os.remove(p)
           assert(core.mkfifo(p, 384))
           local ty = core.stat(p, true).type
           local uid = core.getuid()
           local c = core.chown(p, uid, nil)
           os.remove(p)
           return ty == "fifo" and c == true"#,
    );
    assert!(ok);
}
