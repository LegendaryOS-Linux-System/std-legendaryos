use crate::inotifyx::Inotify;
use crate::procx::Handle;
use crate::ptyx::Pty;
use mlua::prelude::*;
use std::os::fd::RawFd;

fn fd_of(ud: &LuaAnyUserData, which: &str) -> Option<RawFd> {
    if let Ok(h) = ud.borrow::<Handle>() {
        return h.stream_fd(which);
    }
    if let Ok(i) = ud.borrow::<Inotify>() {
        return Some(i.raw_fd());
    }
    if let Ok(p) = ud.borrow::<Pty>() {
        return p.raw_fd();
    }
    None
}

pub fn register(lua: &Lua, t: &LuaTable) -> LuaResult<()> {
    // poll({ {uchwyt, "out"|"err"}, ... }, timeout_sekundy|nil) -> gotowe_indeksy, przerwane
    //  - gotowe: indeksy elementów, z których można czytać bez blokowania (także EOF/HUP)
    //  - przerwane = true, gdy przerwał sygnał (złapany przez signal_catch)
    //  - pusta lista elementów + timeout = zwykłe uśpienie
    t.set(
        "poll",
        lua.create_function(|lua, (items, timeout): (LuaTable, Option<f64>)| {
            let mut fds: Vec<libc::pollfd> = Vec::new();
            let mut idx: Vec<usize> = Vec::new();
            for i in 1..=items.raw_len() {
                let item: LuaTable = items.get(i)?;
                let ud: LuaAnyUserData = item.get(1)?;
                let which: Option<String> = item.get(2)?;
                if let Some(fd) = fd_of(&ud, which.as_deref().unwrap_or("out")) {
                    fds.push(libc::pollfd {
                        fd,
                        events: libc::POLLIN,
                        revents: 0,
                    });
                    idx.push(i);
                }
            }
            let ms: i32 = match timeout {
                None => -1,
                Some(s) => (s.max(0.0) * 1000.0).ceil().min(i32::MAX as f64) as i32,
            };
            let r = unsafe { libc::poll(fds.as_mut_ptr(), fds.len() as libc::nfds_t, ms) };
            let ready = lua.create_table()?;
            let mut interrupted = false;
            if r < 0 {
                let e = std::io::Error::last_os_error();
                if e.raw_os_error() == Some(libc::EINTR) {
                    interrupted = true;
                } else {
                    return Err(LuaError::runtime(format!("poll: {e}")));
                }
            } else {
                for (k, p) in fds.iter().enumerate() {
                    if p.revents != 0 {
                        ready.push(idx[k])?;
                    }
                }
            }
            Ok((ready, interrupted))
        })?,
    )?;
    Ok(())
}
