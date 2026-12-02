use crate::util::*;
use mlua::prelude::*;
use std::ffi::CString;
use std::io;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
use std::os::unix::ffi::OsStrExt;

// ---------------------------------------------------------------- inotify

pub struct Inotify {
    fd: OwnedFd,
}

impl Inotify {
    pub(crate) fn raw_fd(&self) -> RawFd {
        self.fd.as_raw_fd()
    }
}

impl LuaUserData for Inotify {
    fn add_methods<M: LuaUserDataMethods<Self>>(m: &mut M) {
        // add(sciezka, maska) -> wd
        m.add_method("add", |lua, this, (p, mask): (LuaString, u32)| {
            let c = match CString::new(path(&p).as_os_str().as_bytes()) {
                Ok(c) => c,
                Err(_) => return fail_msg("ścieżka zawiera bajt NUL"),
            };
            let wd = unsafe { libc::inotify_add_watch(this.fd.as_raw_fd(), c.as_ptr(), mask) };
            if wd < 0 {
                fail(io::Error::last_os_error())
            } else {
                ok(lua, wd)
            }
        });
        m.add_method("rm", |lua, this, wd: i32| {
            if unsafe { libc::inotify_rm_watch(this.fd.as_raw_fd(), wd) } < 0 {
                fail(io::Error::last_os_error())
            } else {
                ok(lua, true)
            }
        });
        // read(timeout|nil) -> lista zdarzeń {wd, mask, cookie, name}; pusta lista = timeout/przerwanie
        m.add_method("read", |lua, this, timeout: Option<f64>| {
            let fd = this.fd.as_raw_fd();
            let out = lua.create_table()?;
            if let Some(t) = timeout {
                let mut p = libc::pollfd {
                    fd,
                    events: libc::POLLIN,
                    revents: 0,
                };
                let ms = (t.max(0.0) * 1000.0).ceil().min(i32::MAX as f64) as i32;
                let r = unsafe { libc::poll(&mut p, 1, ms) };
                if r < 0 {
                    let e = io::Error::last_os_error();
                    if e.raw_os_error() == Some(libc::EINTR) {
                        return ok(lua, out);
                    }
                    return fail(e);
                }
                if r == 0 {
                    return ok(lua, out);
                }
            }
            let mut buf = vec![0u8; 64 * 1024];
            let k = unsafe { libc::read(fd, buf.as_mut_ptr() as *mut libc::c_void, buf.len()) };
            if k < 0 {
                let e = io::Error::last_os_error();
                if e.raw_os_error() == Some(libc::EINTR) {
                    return ok(lua, out);
                }
                return fail(e);
            }
            let k = k as usize;
            let mut off = 0usize;
            while off + 16 <= k {
                let rd =
                    |o: usize| u32::from_ne_bytes([buf[o], buf[o + 1], buf[o + 2], buf[o + 3]]);
                let wd = rd(off) as i32;
                let mask = rd(off + 4);
                let cookie = rd(off + 8);
                let len = rd(off + 12) as usize;
                let ev = lua.create_table()?;
                ev.set("wd", wd)?;
                ev.set("mask", mask)?;
                ev.set("cookie", cookie)?;
                if len > 0 && off + 16 + len <= k {
                    let raw = &buf[off + 16..off + 16 + len];
                    let end = raw.iter().position(|&b| b == 0).unwrap_or(raw.len());
                    ev.set("name", lua.create_string(&raw[..end])?)?;
                }
                out.push(ev)?;
                off += 16 + len;
            }
            ok(lua, out)
        });
    }
}

// ---------------------------------------------------------------- flock

pub struct Lock {
    fd: Option<OwnedFd>,
}

impl LuaUserData for Lock {
    fn add_methods<M: LuaUserDataMethods<Self>>(m: &mut M) {
        // Zwolnienie blokady = zamknięcie deskryptora (dzieje się też przy GC/zamknięciu procesu).
        m.add_method_mut("unlock", |_, this, ()| {
            if let Some(fd) = this.fd.take() {
                unsafe { libc::flock(fd.as_raw_fd(), libc::LOCK_UN) };
            }
            Ok(true)
        });
        m.add_method("held", |_, this, ()| Ok(this.fd.is_some()));
        // write(dane): zastępuje zawartość pliku blokady (np. PID)
        m.add_method("write", |lua, this, data: LuaString| {
            let fd = match this.fd.as_ref() {
                Some(f) => f.as_raw_fd(),
                None => return fail_msg("blokada zwolniona"),
            };
            let b = data.as_bytes();
            unsafe {
                if libc::ftruncate(fd, 0) < 0 {
                    return fail(io::Error::last_os_error());
                }
                if libc::pwrite(fd, b.as_ptr() as *const libc::c_void, b.len(), 0) < 0 {
                    return fail(io::Error::last_os_error());
                }
            }
            ok(lua, true)
        });
    }
}

/// flock(sciezka, {shared=false, nonblock=false}) -> Lock | nil, msg, errno (EWOULDBLOCK=11 gdy zajęte)
fn flock(lua: &Lua, (p, opts): (LuaString, Option<LuaTable>)) -> Ret {
    let (shared, nonblock) = match &opts {
        Some(o) => (
            o.get::<Option<bool>>("shared")?.unwrap_or(false),
            o.get::<Option<bool>>("nonblock")?.unwrap_or(false),
        ),
        None => (false, false),
    };
    let c = match CString::new(path(&p).as_os_str().as_bytes()) {
        Ok(c) => c,
        Err(_) => return fail_msg("ścieżka zawiera bajt NUL"),
    };
    let fd = unsafe {
        libc::open(
            c.as_ptr(),
            libc::O_RDWR | libc::O_CREAT | libc::O_CLOEXEC,
            0o644,
        )
    };
    if fd < 0 {
        return fail(io::Error::last_os_error());
    }
    let owned = unsafe { OwnedFd::from_raw_fd(fd) };
    let mut op = if shared { libc::LOCK_SH } else { libc::LOCK_EX };
    if nonblock {
        op |= libc::LOCK_NB;
    }
    if unsafe { libc::flock(fd, op) } < 0 {
        return fail(io::Error::last_os_error());
    }
    ok(lua, Lock { fd: Some(owned) })
}

fn inotify_new(lua: &Lua, (): ()) -> Ret {
    let fd = unsafe { libc::inotify_init1(libc::IN_CLOEXEC) };
    if fd < 0 {
        return fail(io::Error::last_os_error());
    }
    ok(
        lua,
        Inotify {
            fd: unsafe { OwnedFd::from_raw_fd(fd) },
        },
    )
}

pub fn register(lua: &Lua, t: &LuaTable) -> LuaResult<()> {
    t.set("inotify_new", lua.create_function(inotify_new)?)?;
    t.set("flock", lua.create_function(flock)?)?;
    let ev = lua.create_table()?;
    for (n, v) in [
        ("access", libc::IN_ACCESS),
        ("modify", libc::IN_MODIFY),
        ("attrib", libc::IN_ATTRIB),
        ("close_write", libc::IN_CLOSE_WRITE),
        ("close_nowrite", libc::IN_CLOSE_NOWRITE),
        ("open", libc::IN_OPEN),
        ("moved_from", libc::IN_MOVED_FROM),
        ("moved_to", libc::IN_MOVED_TO),
        ("create", libc::IN_CREATE),
        ("delete", libc::IN_DELETE),
        ("delete_self", libc::IN_DELETE_SELF),
        ("move_self", libc::IN_MOVE_SELF),
        ("unmount", libc::IN_UNMOUNT),
        ("q_overflow", libc::IN_Q_OVERFLOW),
        ("ignored", libc::IN_IGNORED),
        ("isdir", libc::IN_ISDIR),
        ("onlydir", libc::IN_ONLYDIR),
        ("dont_follow", libc::IN_DONT_FOLLOW),
    ] {
        ev.set(n, v)?;
    }
    t.set("inotify_events", ev)?;
    Ok(())
}
