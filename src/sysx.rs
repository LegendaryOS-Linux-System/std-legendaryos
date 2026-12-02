use crate::util::*;
use mlua::prelude::*;
use std::ffi::{CStr, CString};
use std::os::unix::ffi::OsStrExt;
use std::sync::atomic::{AtomicU64, Ordering};

static PENDING: AtomicU64 = AtomicU64::new(0);

extern "C" fn on_signal(sig: libc::c_int) {
    if sig > 0 && sig < 64 {
        PENDING.fetch_or(1u64 << sig, Ordering::Relaxed);
    }
}

fn valid_name(n: &[u8]) -> bool {
    !n.is_empty() && !n.contains(&b'=') && !n.contains(&0)
}

pub fn register(lua: &Lua, t: &LuaTable) -> LuaResult<()> {
    // --- środowisko ---
    t.set(
        "environ",
        lua.create_function(|lua, ()| {
            let out = lua.create_table()?;
            for (k, v) in std::env::vars_os() {
                out.set(
                    lua.create_string(k.as_bytes())?,
                    lua.create_string(v.as_bytes())?,
                )?;
            }
            Ok(out)
        })?,
    )?;
    t.set(
        "getenv",
        lua.create_function(|lua, k: LuaString| {
            Ok(match std::env::var_os(os(&k)) {
                Some(v) => Some(lua.create_string(v.as_bytes())?),
                None => None,
            })
        })?,
    )?;
    t.set(
        "setenv",
        lua.create_function(|lua, (k, v): (LuaString, LuaString)| {
            if !valid_name(&k.as_bytes()) || v.as_bytes().contains(&0) {
                return fail_msg("niepoprawna nazwa lub wartość zmiennej środowiskowej");
            }
            std::env::set_var(os(&k), os(&v));
            ok(lua, true)
        })?,
    )?;
    t.set(
        "unsetenv",
        lua.create_function(|lua, k: LuaString| {
            if !valid_name(&k.as_bytes()) {
                return fail_msg("niepoprawna nazwa zmiennej środowiskowej");
            }
            std::env::remove_var(os(&k));
            ok(lua, true)
        })?,
    )?;

    // --- proces / system ---
    t.set(
        "getpid",
        lua.create_function(|_, ()| Ok(std::process::id()))?,
    )?;
    t.set(
        "getppid",
        lua.create_function(|_, ()| Ok(unsafe { libc::getppid() }))?,
    )?;
    t.set(
        "getuid",
        lua.create_function(|_, ()| Ok(unsafe { libc::getuid() }))?,
    )?;
    t.set(
        "geteuid",
        lua.create_function(|_, ()| Ok(unsafe { libc::geteuid() }))?,
    )?;
    t.set(
        "getgid",
        lua.create_function(|_, ()| Ok(unsafe { libc::getgid() }))?,
    )?;
    t.set(
        "getegid",
        lua.create_function(|_, ()| Ok(unsafe { libc::getegid() }))?,
    )?;
    t.set(
        "isatty",
        lua.create_function(|_, fd: i32| Ok(unsafe { libc::isatty(fd) } == 1))?,
    )?;
    t.set(
        "hostname",
        lua.create_function(|lua, ()| {
            let mut buf = [0u8; 256];
            let r = unsafe { libc::gethostname(buf.as_mut_ptr() as *mut libc::c_char, buf.len()) };
            if r != 0 {
                return fail(std::io::Error::last_os_error());
            }
            let end = buf.iter().position(|&b| b == 0).unwrap_or(buf.len());
            ok(lua, lua.create_string(&buf[..end])?)
        })?,
    )?;
    t.set(
        "monotonic",
        lua.create_function(|_, ()| {
            let mut ts = libc::timespec {
                tv_sec: 0,
                tv_nsec: 0,
            };
            unsafe { libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut ts) };
            Ok(ts.tv_sec as f64 + ts.tv_nsec as f64 / 1e9)
        })?,
    )?;
    t.set(
        "realtime",
        lua.create_function(|_, ()| {
            let mut ts = libc::timespec {
                tv_sec: 0,
                tv_nsec: 0,
            };
            unsafe { libc::clock_gettime(libc::CLOCK_REALTIME, &mut ts) };
            Ok(ts.tv_sec as f64 + ts.tv_nsec as f64 / 1e9)
        })?,
    )?;
    // true = przespano całość, false = przerwane sygnałem (złapanym przez signal_catch)
    t.set(
        "sleep",
        lua.create_function(|_, secs: f64| {
            let secs = secs.max(0.0);
            let req = libc::timespec {
                tv_sec: secs.trunc() as libc::time_t,
                tv_nsec: (secs.fract() * 1e9) as libc::c_long,
            };
            let mut rem = libc::timespec {
                tv_sec: 0,
                tv_nsec: 0,
            };
            Ok(unsafe { libc::nanosleep(&req, &mut rem) } == 0)
        })?,
    )?;

    // --- sygnały ---
    let sigs = lua.create_table()?;
    for (n, v) in [
        ("HUP", libc::SIGHUP),
        ("INT", libc::SIGINT),
        ("QUIT", libc::SIGQUIT),
        ("ABRT", libc::SIGABRT),
        ("KILL", libc::SIGKILL),
        ("USR1", libc::SIGUSR1),
        ("USR2", libc::SIGUSR2),
        ("PIPE", libc::SIGPIPE),
        ("ALRM", libc::SIGALRM),
        ("TERM", libc::SIGTERM),
        ("CHLD", libc::SIGCHLD),
        ("CONT", libc::SIGCONT),
        ("STOP", libc::SIGSTOP),
        ("TSTP", libc::SIGTSTP),
        ("WINCH", libc::SIGWINCH),
    ] {
        sigs.set(n, v)?;
    }
    t.set("signals", sigs)?;

    t.set(
        "kill",
        lua.create_function(|lua, (pid, sig): (i32, Option<i32>)| {
            if unsafe { libc::kill(pid, sig.unwrap_or(libc::SIGTERM)) } == 0 {
                ok(lua, true)
            } else {
                fail(std::io::Error::last_os_error())
            }
        })?,
    )?;
    t.set(
        "signal_catch",
        lua.create_function(|lua, sig: i32| {
            unsafe {
                let mut sa: libc::sigaction = std::mem::zeroed();
                sa.sa_sigaction = on_signal as extern "C" fn(libc::c_int) as usize;
                libc::sigemptyset(&mut sa.sa_mask);
                sa.sa_flags = 0; // bez SA_RESTART: sleep() zostaje przerwany
                if libc::sigaction(sig, &sa, std::ptr::null_mut()) != 0 {
                    return fail(std::io::Error::last_os_error());
                }
            }
            ok(lua, true)
        })?,
    )?;
    t.set(
        "signal_ignore",
        lua.create_function(|lua, sig: i32| {
            if unsafe { libc::signal(sig, libc::SIG_IGN) } == libc::SIG_ERR {
                return fail(std::io::Error::last_os_error());
            }
            ok(lua, true)
        })?,
    )?;
    t.set(
        "signal_default",
        lua.create_function(|lua, sig: i32| {
            if unsafe { libc::signal(sig, libc::SIG_DFL) } == libc::SIG_ERR {
                return fail(std::io::Error::last_os_error());
            }
            ok(lua, true)
        })?,
    )?;
    // zwraca listę numerów sygnałów złapanych od ostatniego wywołania
    t.set(
        "signal_poll",
        lua.create_function(|lua, ()| {
            let bits = PENDING.swap(0, Ordering::Relaxed);
            let out = lua.create_table()?;
            for s in 1..64 {
                if bits & (1u64 << s) != 0 {
                    out.push(s)?;
                }
            }
            Ok(out)
        })?,
    )?;
    // --- uname / CPU ---
    t.set(
        "uname",
        lua.create_function(|lua, ()| {
            let mut u: libc::utsname = unsafe { std::mem::zeroed() };
            if unsafe { libc::uname(&mut u) } != 0 {
                return fail(std::io::Error::last_os_error());
            }
            let f = |a: &[libc::c_char]| -> Vec<u8> {
                let c = unsafe { CStr::from_ptr(a.as_ptr()) };
                c.to_bytes().to_vec()
            };
            let t = lua.create_table()?;
            t.set("sysname", lua.create_string(f(&u.sysname))?)?;
            t.set("nodename", lua.create_string(f(&u.nodename))?)?;
            t.set("release", lua.create_string(f(&u.release))?)?;
            t.set("version", lua.create_string(f(&u.version))?)?;
            t.set("machine", lua.create_string(f(&u.machine))?)?;
            ok(lua, t)
        })?,
    )?;
    t.set(
        "ncpu",
        lua.create_function(|_, ()| {
            let n = unsafe { libc::sysconf(libc::_SC_NPROCESSORS_ONLN) };
            Ok(if n < 1 { 1 } else { n })
        })?,
    )?;

    // --- użytkownicy i grupy (nil, nil, nil = nie znaleziono) ---
    t.set(
        "getpw",
        lua.create_function(|lua, who: LuaValue| {
            let mut pwd: libc::passwd = unsafe { std::mem::zeroed() };
            let mut res: *mut libc::passwd = std::ptr::null_mut();
            let mut size = 16384usize;
            loop {
                let mut buf = vec![0 as libc::c_char; size];
                let rc = match &who {
                    LuaValue::Integer(n) => unsafe {
                        libc::getpwuid_r(
                            *n as libc::uid_t,
                            &mut pwd,
                            buf.as_mut_ptr(),
                            size,
                            &mut res,
                        )
                    },
                    LuaValue::String(s) => {
                        let c = match CString::new(s.as_bytes().to_vec()) {
                            Ok(c) => c,
                            Err(_) => return fail_msg("nazwa zawiera NUL"),
                        };
                        unsafe {
                            libc::getpwnam_r(c.as_ptr(), &mut pwd, buf.as_mut_ptr(), size, &mut res)
                        }
                    }
                    _ => return fail_msg("getpw: oczekiwano uid (liczba) lub nazwy (napis)"),
                };
                if rc == libc::ERANGE && size < (1 << 20) {
                    size *= 4;
                    continue;
                }
                if rc != 0 {
                    return fail(std::io::Error::from_raw_os_error(rc));
                }
                if res.is_null() {
                    return Ok((LuaValue::Nil, None, None));
                }
                let cs = |p: *const libc::c_char| unsafe { CStr::from_ptr(p).to_bytes().to_vec() };
                let t = lua.create_table()?;
                t.set("name", lua.create_string(cs(pwd.pw_name))?)?;
                t.set("uid", pwd.pw_uid)?;
                t.set("gid", pwd.pw_gid)?;
                t.set("gecos", lua.create_string(cs(pwd.pw_gecos))?)?;
                t.set("dir", lua.create_string(cs(pwd.pw_dir))?)?;
                t.set("shell", lua.create_string(cs(pwd.pw_shell))?)?;
                return ok(lua, t);
            }
        })?,
    )?;
    t.set(
        "getgr",
        lua.create_function(|lua, who: LuaValue| {
            let mut grp: libc::group = unsafe { std::mem::zeroed() };
            let mut res: *mut libc::group = std::ptr::null_mut();
            let mut size = 16384usize;
            loop {
                let mut buf = vec![0 as libc::c_char; size];
                let rc = match &who {
                    LuaValue::Integer(n) => unsafe {
                        libc::getgrgid_r(
                            *n as libc::gid_t,
                            &mut grp,
                            buf.as_mut_ptr(),
                            size,
                            &mut res,
                        )
                    },
                    LuaValue::String(s) => {
                        let c = match CString::new(s.as_bytes().to_vec()) {
                            Ok(c) => c,
                            Err(_) => return fail_msg("nazwa zawiera NUL"),
                        };
                        unsafe {
                            libc::getgrnam_r(c.as_ptr(), &mut grp, buf.as_mut_ptr(), size, &mut res)
                        }
                    }
                    _ => return fail_msg("getgr: oczekiwano gid (liczba) lub nazwy (napis)"),
                };
                if rc == libc::ERANGE && size < (1 << 20) {
                    size *= 4;
                    continue;
                }
                if rc != 0 {
                    return fail(std::io::Error::from_raw_os_error(rc));
                }
                if res.is_null() {
                    return Ok((LuaValue::Nil, None, None));
                }
                let t = lua.create_table()?;
                t.set(
                    "name",
                    lua.create_string(unsafe { CStr::from_ptr(grp.gr_name) }.to_bytes())?,
                )?;
                t.set("gid", grp.gr_gid)?;
                let members = lua.create_table()?;
                let mut i = 0isize;
                unsafe {
                    while !grp.gr_mem.is_null() && !(*grp.gr_mem.offset(i)).is_null() {
                        members.push(
                            lua.create_string(CStr::from_ptr(*grp.gr_mem.offset(i)).to_bytes())?,
                        )?;
                        i += 1;
                    }
                }
                t.set("members", members)?;
                return ok(lua, t);
            }
        })?,
    )?;
    Ok(())
}
