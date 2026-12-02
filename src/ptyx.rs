use crate::procx::build;
use crate::util::*;
use mlua::prelude::*;
use std::ffi::CStr;
use std::io;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
use std::os::unix::process::{CommandExt, ExitStatusExt};
use std::process::{Child, Stdio};

pub struct Pty {
    master: Option<OwnedFd>,
    child: Child,
}

impl Pty {
    pub(crate) fn raw_fd(&self) -> Option<RawFd> {
        self.master.as_ref().map(|m| m.as_raw_fd())
    }
}

fn set_winsize(fd: RawFd, rows: u16, cols: u16) -> io::Result<()> {
    let ws = libc::winsize {
        ws_row: rows,
        ws_col: cols,
        ws_xpixel: 0,
        ws_ypixel: 0,
    };
    if unsafe { libc::ioctl(fd, libc::TIOCSWINSZ, &ws) } < 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

fn open_pty(rows: u16, cols: u16) -> io::Result<(OwnedFd, OwnedFd)> {
    unsafe {
        let m = libc::posix_openpt(libc::O_RDWR | libc::O_NOCTTY | libc::O_CLOEXEC);
        if m < 0 {
            return Err(io::Error::last_os_error());
        }
        let master = OwnedFd::from_raw_fd(m);
        if libc::grantpt(m) != 0 || libc::unlockpt(m) != 0 {
            return Err(io::Error::last_os_error());
        }
        let mut buf = [0 as libc::c_char; 256];
        if libc::ptsname_r(m, buf.as_mut_ptr(), buf.len()) != 0 {
            return Err(io::Error::last_os_error());
        }
        let name = CStr::from_ptr(buf.as_ptr());
        let s = libc::open(
            name.as_ptr(),
            libc::O_RDWR | libc::O_NOCTTY | libc::O_CLOEXEC,
        );
        if s < 0 {
            return Err(io::Error::last_os_error());
        }
        let slave = OwnedFd::from_raw_fd(s);
        set_winsize(m, rows, cols)?;
        Ok((master, slave))
    }
}

fn status_pair(s: std::process::ExitStatus) -> (Option<i32>, Option<i32>) {
    (s.code(), s.signal())
}

impl LuaUserData for Pty {
    fn add_methods<M: LuaUserDataMethods<Self>>(m: &mut M) {
        m.add_method("pid", |_, this, ()| Ok(this.child.id()));
        // read(n, timeout) -> string | false (timeout) | nil (koniec: proces zamknął PTY)
        m.add_method(
            "read",
            |lua, this, (n, timeout): (Option<usize>, Option<f64>)| {
                let fd = match this.raw_fd() {
                    Some(fd) => fd,
                    None => return fail_msg("PTY zamknięty"),
                };
                if let Some(t) = timeout {
                    let mut p = libc::pollfd {
                        fd,
                        events: libc::POLLIN,
                        revents: 0,
                    };
                    let ms = (t.max(0.0) * 1000.0).ceil().min(i32::MAX as f64) as i32;
                    let r = unsafe { libc::poll(&mut p, 1, ms) };
                    if r < 0 {
                        return fail(io::Error::last_os_error());
                    }
                    if r == 0 {
                        return ok(lua, false);
                    }
                }
                let mut buf = vec![0u8; n.unwrap_or(4096).max(1)];
                let k = unsafe { libc::read(fd, buf.as_mut_ptr() as *mut libc::c_void, buf.len()) };
                if k < 0 {
                    let e = io::Error::last_os_error();
                    // EIO na masterze = wszystkie końcówki slave zamknięte (proces się skończył)
                    if e.raw_os_error() == Some(libc::EIO) {
                        return ok(lua, LuaValue::Nil);
                    }
                    return fail(e);
                }
                if k == 0 {
                    return ok(lua, LuaValue::Nil);
                }
                ok(lua, lua.create_string(&buf[..k as usize])?)
            },
        );
        m.add_method("write", |lua, this, data: LuaString| {
            let fd = match this.raw_fd() {
                Some(fd) => fd,
                None => return fail_msg("PTY zamknięty"),
            };
            let bytes = data.as_bytes();
            let mut off = 0usize;
            while off < bytes.len() {
                let k = unsafe {
                    libc::write(
                        fd,
                        bytes[off..].as_ptr() as *const libc::c_void,
                        bytes.len() - off,
                    )
                };
                if k < 0 {
                    let e = io::Error::last_os_error();
                    if e.raw_os_error() == Some(libc::EINTR) {
                        continue;
                    }
                    return fail(e);
                }
                off += k as usize;
            }
            ok(lua, true)
        });
        m.add_method("resize", |lua, this, (rows, cols): (u16, u16)| {
            match this.raw_fd() {
                Some(fd) => match set_winsize(fd, rows, cols) {
                    Ok(_) => ok(lua, true),
                    Err(e) => fail(e),
                },
                None => fail_msg("PTY zamknięty"),
            }
        });
        m.add_method_mut("wait", |lua, this, ()| match this.child.wait() {
            Ok(st) => status_pair(st).into_lua_multi(lua),
            Err(e) => Err(LuaError::runtime(clean_msg(&e))),
        });
        m.add_method_mut("try_wait", |lua, this, ()| match this.child.try_wait() {
            Ok(Some(st)) => status_pair(st).into_lua_multi(lua),
            Ok(None) => false.into_lua_multi(lua),
            Err(e) => Err(LuaError::runtime(clean_msg(&e))),
        });
        m.add_method("kill", |lua, this, sig: Option<i32>| {
            let r = unsafe { libc::kill(this.child.id() as i32, sig.unwrap_or(libc::SIGTERM)) };
            if r == 0 {
                ok(lua, true)
            } else {
                fail(io::Error::last_os_error())
            }
        });
        // Sygnał do całej sesji/grupy (dziecko jest liderem sesji).
        m.add_method("kill_group", |lua, this, sig: Option<i32>| {
            let r = unsafe { libc::kill(-(this.child.id() as i32), sig.unwrap_or(libc::SIGTERM)) };
            if r == 0 {
                ok(lua, true)
            } else {
                fail(io::Error::last_os_error())
            }
        });
        // Zamyka master: proces dostaje SIGHUP.
        m.add_method_mut("close", |_, this, ()| {
            this.master.take();
            Ok(true)
        });
    }
}

/// pty_spawn(spec, {rows, cols}) -> Pty
fn pty_spawn(lua: &Lua, (spec, opts): (LuaTable, Option<LuaTable>)) -> Ret {
    let (rows, cols) = match &opts {
        Some(o) => (
            o.get::<Option<u16>>("rows")?.unwrap_or(24),
            o.get::<Option<u16>>("cols")?.unwrap_or(80),
        ),
        None => (24, 80),
    };
    let (mut cmd, name) = build(&spec)?;
    let (master, slave) = match open_pty(rows, cols) {
        Ok(p) => p,
        Err(e) => return fail(e),
    };
    for which in 0..3 {
        let dup = match slave.try_clone() {
            Ok(d) => d,
            Err(e) => return fail(e),
        };
        match which {
            0 => cmd.stdin(Stdio::from(dup)),
            1 => cmd.stdout(Stdio::from(dup)),
            _ => cmd.stderr(Stdio::from(dup)),
        };
    }
    unsafe {
        cmd.pre_exec(|| {
            if libc::setsid() < 0 {
                return Err(io::Error::last_os_error());
            }
            // slave (fd 0) staje się terminalem sterującym nowej sesji
            if libc::ioctl(0, libc::TIOCSCTTY as _, 0) < 0 {
                return Err(io::Error::last_os_error());
            }
            Ok(())
        });
    }
    match cmd.spawn() {
        Ok(child) => {
            drop(cmd);
            drop(slave);
            ok(
                lua,
                Pty {
                    master: Some(master),
                    child,
                },
            )
        }
        Err(e) => {
            let (_, msg, code) = fail(e)?;
            Ok((
                LuaValue::Nil,
                Some(format!("{}: {}", name, msg.unwrap_or_default())),
                code,
            ))
        }
    }
}

pub fn register(lua: &Lua, t: &LuaTable) -> LuaResult<()> {
    t.set("pty_spawn", lua.create_function(pty_spawn)?)?;
    Ok(())
}
