use crate::util::*;
use mlua::prelude::*;
use std::ffi::CString;
use std::fs;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{DirBuilderExt, FileTypeExt, MetadataExt, PermissionsExt};

fn type_name(ft: &fs::FileType) -> &'static str {
    if ft.is_file() {
        "file"
    } else if ft.is_dir() {
        "dir"
    } else if ft.is_symlink() {
        "link"
    } else if ft.is_fifo() {
        "fifo"
    } else if ft.is_socket() {
        "socket"
    } else if ft.is_char_device() {
        "char"
    } else if ft.is_block_device() {
        "block"
    } else {
        "unknown"
    }
}

fn secs(s: i64, ns: i64) -> f64 {
    s as f64 + ns as f64 / 1e9
}

fn meta_table(lua: &Lua, m: &fs::Metadata) -> LuaResult<LuaTable> {
    let t = lua.create_table()?;
    t.set("type", type_name(&m.file_type()))?;
    t.set("size", m.len())?;
    t.set("mode", m.mode() & 0o7777)?;
    t.set("mtime", secs(m.mtime(), m.mtime_nsec()))?;
    t.set("atime", secs(m.atime(), m.atime_nsec()))?;
    t.set("ctime", secs(m.ctime(), m.ctime_nsec()))?;
    t.set("uid", m.uid())?;
    t.set("gid", m.gid())?;
    t.set("nlink", m.nlink())?;
    t.set("ino", m.ino())?;
    t.set("dev", m.dev())?;
    Ok(t)
}

fn cstr(p: &std::path::Path) -> Option<CString> {
    CString::new(p.as_os_str().as_bytes()).ok()
}

pub fn register(lua: &Lua, t: &LuaTable) -> LuaResult<()> {
    t.set(
        "stat",
        lua.create_function(|lua, (p, follow): (LuaString, Option<bool>)| {
            let p = path(&p);
            let r = if follow.unwrap_or(true) {
                fs::metadata(&p)
            } else {
                fs::symlink_metadata(&p)
            };
            match r {
                Ok(m) => ok(lua, meta_table(lua, &m)?),
                Err(e) => fail(e),
            }
        })?,
    )?;

    t.set(
        "readdir",
        lua.create_function(|lua, p: LuaString| {
            let rd = match fs::read_dir(path(&p)) {
                Ok(r) => r,
                Err(e) => return fail(e),
            };
            let out = lua.create_table()?;
            for ent in rd {
                let ent = match ent {
                    Ok(e) => e,
                    Err(e) => return fail(e),
                };
                let item = lua.create_table()?;
                item.set("name", lua.create_string(bytes_of(&ent.file_name()))?)?;
                let ty = ent
                    .file_type()
                    .map(|ft| type_name(&ft))
                    .unwrap_or("unknown");
                item.set("type", ty)?;
                out.push(item)?;
            }
            ok(lua, out)
        })?,
    )?;

    t.set(
        "mkdir",
        lua.create_function(|lua, (p, mode): (LuaString, Option<u32>)| {
            wrap(
                lua,
                fs::DirBuilder::new()
                    .mode(mode.unwrap_or(0o777))
                    .create(path(&p))
                    .map(|_| true),
            )
        })?,
    )?;
    t.set(
        "rmdir",
        lua.create_function(|lua, p: LuaString| wrap(lua, fs::remove_dir(path(&p)).map(|_| true)))?,
    )?;
    t.set(
        "unlink",
        lua.create_function(|lua, p: LuaString| {
            wrap(lua, fs::remove_file(path(&p)).map(|_| true))
        })?,
    )?;
    t.set(
        "rename",
        lua.create_function(|lua, (a, b): (LuaString, LuaString)| {
            wrap(lua, fs::rename(path(&a), path(&b)).map(|_| true))
        })?,
    )?;
    t.set(
        "symlink",
        lua.create_function(|lua, (target, link): (LuaString, LuaString)| {
            wrap(
                lua,
                std::os::unix::fs::symlink(path(&target), path(&link)).map(|_| true),
            )
        })?,
    )?;
    t.set(
        "hardlink",
        lua.create_function(|lua, (a, b): (LuaString, LuaString)| {
            wrap(lua, fs::hard_link(path(&a), path(&b)).map(|_| true))
        })?,
    )?;
    t.set(
        "readlink",
        lua.create_function(|lua, p: LuaString| match fs::read_link(path(&p)) {
            Ok(l) => ok(lua, lua.create_string(l.as_os_str().as_bytes())?),
            Err(e) => fail(e),
        })?,
    )?;
    t.set(
        "realpath",
        lua.create_function(|lua, p: LuaString| match fs::canonicalize(path(&p)) {
            Ok(l) => ok(lua, lua.create_string(l.as_os_str().as_bytes())?),
            Err(e) => fail(e),
        })?,
    )?;
    t.set(
        "chmod",
        lua.create_function(|lua, (p, mode): (LuaString, u32)| {
            wrap(
                lua,
                fs::set_permissions(path(&p), fs::Permissions::from_mode(mode)).map(|_| true),
            )
        })?,
    )?;
    t.set(
        "copy_file",
        lua.create_function(|lua, (a, b): (LuaString, LuaString)| {
            wrap(lua, fs::copy(path(&a), path(&b)))
        })?,
    )?;
    t.set(
        "truncate",
        lua.create_function(|lua, (p, len): (LuaString, u64)| {
            wrap(
                lua,
                fs::OpenOptions::new()
                    .write(true)
                    .open(path(&p))
                    .and_then(|f| f.set_len(len))
                    .map(|_| true),
            )
        })?,
    )?;

    // utime(path, atime?, mtime?) w sekundach (float); bez argumentów = "teraz" (touch)
    t.set(
        "utime",
        lua.create_function(|lua, (p, a, m): (LuaString, Option<f64>, Option<f64>)| {
            let c = match cstr(&path(&p)) {
                Some(c) => c,
                None => return fail_msg("ścieżka zawiera bajt NUL"),
            };
            let ts = |v: f64| libc::timespec {
                tv_sec: v.floor() as libc::time_t,
                tv_nsec: ((v - v.floor()) * 1e9) as libc::c_long,
            };
            let r = unsafe {
                if a.is_none() && m.is_none() {
                    libc::utimensat(libc::AT_FDCWD, c.as_ptr(), std::ptr::null(), 0)
                } else {
                    let now = libc::timespec {
                        tv_sec: 0,
                        tv_nsec: libc::UTIME_NOW,
                    };
                    let times = [a.map(ts).unwrap_or(now), m.map(ts).unwrap_or(now)];
                    libc::utimensat(libc::AT_FDCWD, c.as_ptr(), times.as_ptr(), 0)
                }
            };
            if r == 0 {
                ok(lua, true)
            } else {
                fail(std::io::Error::last_os_error())
            }
        })?,
    )?;

    t.set(
        "access",
        lua.create_function(|_, (p, mode): (LuaString, Option<String>)| {
            let mut m = 0;
            for c in mode.unwrap_or_else(|| "f".into()).chars() {
                m |= match c {
                    'r' => libc::R_OK,
                    'w' => libc::W_OK,
                    'x' => libc::X_OK,
                    _ => libc::F_OK,
                };
            }
            Ok(match cstr(&path(&p)) {
                Some(c) => unsafe { libc::access(c.as_ptr(), m) == 0 },
                None => false,
            })
        })?,
    )?;

    t.set(
        "mkdtemp",
        lua.create_function(|lua, (dir, prefix): (LuaString, Option<LuaString>)| {
            let mut tpl = path(&dir).as_os_str().as_bytes().to_vec();
            tpl.push(b'/');
            tpl.extend_from_slice(
                prefix
                    .map(|p| p.as_bytes().to_vec())
                    .unwrap_or_else(|| b"tmp.".to_vec())
                    .as_slice(),
            );
            tpl.extend_from_slice(b"XXXXXX");
            let c = match CString::new(tpl) {
                Ok(c) => c,
                Err(_) => return fail_msg("ścieżka zawiera bajt NUL"),
            };
            let raw = c.into_raw();
            let r = unsafe { libc::mkdtemp(raw) };
            let c = unsafe { CString::from_raw(raw) };
            if r.is_null() {
                return fail(std::io::Error::last_os_error());
            }
            ok(lua, lua.create_string(c.as_bytes())?)
        })?,
    )?;

    t.set(
        "mkstemp",
        lua.create_function(|lua, (dir, prefix): (LuaString, Option<LuaString>)| {
            let mut tpl = path(&dir).as_os_str().as_bytes().to_vec();
            tpl.push(b'/');
            tpl.extend_from_slice(
                prefix
                    .map(|p| p.as_bytes().to_vec())
                    .unwrap_or_else(|| b"tmp.".to_vec())
                    .as_slice(),
            );
            tpl.extend_from_slice(b"XXXXXX");
            let c = match CString::new(tpl) {
                Ok(c) => c,
                Err(_) => return fail_msg("ścieżka zawiera bajt NUL"),
            };
            let raw = c.into_raw();
            let fd = unsafe { libc::mkstemp(raw) };
            let c = unsafe { CString::from_raw(raw) };
            if fd < 0 {
                return fail(std::io::Error::last_os_error());
            }
            unsafe { libc::close(fd) };
            ok(lua, lua.create_string(c.as_bytes())?)
        })?,
    )?;

    t.set(
        "getcwd",
        lua.create_function(|lua, ()| match std::env::current_dir() {
            Ok(p) => ok(lua, lua.create_string(p.as_os_str().as_bytes())?),
            Err(e) => fail(e),
        })?,
    )?;
    t.set(
        "chdir",
        lua.create_function(|lua, p: LuaString| {
            wrap(lua, std::env::set_current_dir(path(&p)).map(|_| true))
        })?,
    )?;
    t.set(
        "umask",
        lua.create_function(|_, m: Option<u32>| unsafe {
            Ok(match m {
                Some(m) => libc::umask(m as libc::mode_t) as u32,
                None => {
                    let old = libc::umask(0);
                    libc::umask(old);
                    old as u32
                }
            })
        })?,
    )?;
    // chown(sciezka, uid|nil, gid|nil, follow): nil = bez zmiany; follow=false => lchown
    t.set(
        "chown",
        lua.create_function(
            |lua, (p, uid, gid, follow): (LuaString, Option<u32>, Option<u32>, Option<bool>)| {
                let c = match CString::new(path(&p).as_os_str().as_bytes()) {
                    Ok(c) => c,
                    Err(_) => return fail_msg("ścieżka zawiera bajt NUL"),
                };
                let u = uid.unwrap_or(u32::MAX);
                let g = gid.unwrap_or(u32::MAX);
                let r = unsafe {
                    if follow.unwrap_or(true) {
                        libc::chown(c.as_ptr(), u, g)
                    } else {
                        libc::lchown(c.as_ptr(), u, g)
                    }
                };
                if r == 0 {
                    ok(lua, true)
                } else {
                    fail(std::io::Error::last_os_error())
                }
            },
        )?,
    )?;
    t.set(
        "mkfifo",
        lua.create_function(|lua, (p, mode): (LuaString, Option<u32>)| {
            let c = match CString::new(path(&p).as_os_str().as_bytes()) {
                Ok(c) => c,
                Err(_) => return fail_msg("ścieżka zawiera bajt NUL"),
            };
            let r = unsafe { libc::mkfifo(c.as_ptr(), mode.unwrap_or(0o644) as libc::mode_t) };
            if r == 0 {
                ok(lua, true)
            } else {
                fail(std::io::Error::last_os_error())
            }
        })?,
    )?;
    // statvfs(sciezka) -> {bsize, frsize, blocks, bfree, bavail, files, ffree, favail, namemax, flag, fsid}
    t.set(
        "statvfs",
        lua.create_function(|lua, p: LuaString| {
            let c = match CString::new(path(&p).as_os_str().as_bytes()) {
                Ok(c) => c,
                Err(_) => return fail_msg("ścieżka zawiera bajt NUL"),
            };
            let mut v: libc::statvfs = unsafe { std::mem::zeroed() };
            if unsafe { libc::statvfs(c.as_ptr(), &mut v) } != 0 {
                return fail(std::io::Error::last_os_error());
            }
            let t = lua.create_table()?;
            t.set("bsize", v.f_bsize as u64)?;
            t.set("frsize", v.f_frsize as u64)?;
            t.set("blocks", v.f_blocks as u64)?;
            t.set("bfree", v.f_bfree as u64)?;
            t.set("bavail", v.f_bavail as u64)?;
            t.set("files", v.f_files as u64)?;
            t.set("ffree", v.f_ffree as u64)?;
            t.set("favail", v.f_favail as u64)?;
            t.set("namemax", v.f_namemax as u64)?;
            t.set("flag", v.f_flag as u64)?;
            t.set("fsid", v.f_fsid as u64)?;
            ok(lua, t)
        })?,
    )?;
    Ok(())
}
