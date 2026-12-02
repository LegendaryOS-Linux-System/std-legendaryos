use mlua::prelude::*;
use std::ffi::{OsStr, OsString};
use std::io;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::PathBuf;

/// Każda funkcja natywna zwraca (wartość, nil, nil) albo (nil, komunikat, errno).
pub type Ret = LuaResult<(LuaValue, Option<String>, Option<i32>)>;

pub fn ok<T: IntoLua>(lua: &Lua, v: T) -> Ret {
    Ok((v.into_lua(lua)?, None, None))
}

pub fn clean_msg(e: &io::Error) -> String {
    let s = e.to_string();
    match s.rfind(" (os error") {
        Some(i) => s[..i].to_string(),
        None => s,
    }
}

pub fn fail(e: io::Error) -> Ret {
    Ok((
        LuaValue::Nil,
        Some(clean_msg(&e)),
        Some(e.raw_os_error().unwrap_or(0)),
    ))
}

pub fn fail_msg(msg: impl Into<String>) -> Ret {
    Ok((LuaValue::Nil, Some(msg.into()), Some(0)))
}

pub fn wrap<T: IntoLua>(lua: &Lua, r: io::Result<T>) -> Ret {
    match r {
        Ok(v) => ok(lua, v),
        Err(e) => fail(e),
    }
}

pub fn os(s: &LuaString) -> OsString {
    OsString::from_vec(s.as_bytes().to_vec())
}

pub fn path(s: &LuaString) -> PathBuf {
    PathBuf::from(os(s))
}

pub fn bytes_of(p: &OsStr) -> &[u8] {
    p.as_bytes()
}
