use crate::util::*;
use mlua::prelude::*;
use sha2::digest::DynDigest;
use std::fs::File;
use std::io::Read;

pub fn new_hasher(algo: &str) -> Option<Box<dyn DynDigest + Send>> {
    match algo {
        "md5" => Some(Box::new(md5::Md5::default())),
        "sha1" => Some(Box::new(sha1::Sha1::default())),
        "sha256" => Some(Box::new(sha2::Sha256::default())),
        "sha384" => Some(Box::new(sha2::Sha384::default())),
        "sha512" => Some(Box::new(sha2::Sha512::default())),
        _ => None,
    }
}

pub fn hex(b: &[u8]) -> String {
    const D: &[u8; 16] = b"0123456789abcdef";
    let mut s = String::with_capacity(b.len() * 2);
    for x in b {
        s.push(D[(x >> 4) as usize] as char);
        s.push(D[(x & 15) as usize] as char);
    }
    s
}

pub const ALGOS: [&str; 5] = ["md5", "sha1", "sha256", "sha384", "sha512"];

fn out(lua: &Lua, digest: &[u8], raw: bool) -> LuaResult<LuaValue> {
    if raw {
        Ok(LuaValue::String(lua.create_string(digest)?))
    } else {
        Ok(LuaValue::String(lua.create_string(hex(digest))?))
    }
}

struct Hasher {
    inner: Option<Box<dyn DynDigest + Send>>,
}

impl LuaUserData for Hasher {
    fn add_methods<M: LuaUserDataMethods<Self>>(m: &mut M) {
        m.add_method_mut("update", |_, this, data: LuaString| {
            match this.inner.as_mut() {
                Some(h) => h.update(&data.as_bytes()),
                None => return Err(LuaError::runtime("hasher już zakończony")),
            }
            Ok(true)
        });
        m.add_method_mut("finish", |lua, this, raw: Option<bool>| {
            match this.inner.take() {
                Some(h) => out(lua, &h.finalize(), raw.unwrap_or(false)),
                None => Err(LuaError::runtime("hasher już zakończony")),
            }
        });
    }
}

pub fn register(lua: &Lua, t: &LuaTable) -> LuaResult<()> {
    // hash(algo, dane, raw) -> hex | surowe bajty
    t.set(
        "hash",
        lua.create_function(
            |lua, (algo, data, raw): (String, LuaString, Option<bool>)| match new_hasher(&algo) {
                Some(mut h) => {
                    h.update(&data.as_bytes());
                    ok(lua, out(lua, &h.finalize(), raw.unwrap_or(false))?)
                }
                None => fail_msg(format!("nieznany algorytm: {algo}")),
            },
        )?,
    )?;
    // hash_file(algo, sciezka, raw): strumieniowo, bez wczytywania pliku do pamięci
    t.set(
        "hash_file",
        lua.create_function(|lua, (algo, p, raw): (String, LuaString, Option<bool>)| {
            let mut h = match new_hasher(&algo) {
                Some(h) => h,
                None => return fail_msg(format!("nieznany algorytm: {algo}")),
            };
            let mut f = match File::open(path(&p)) {
                Ok(f) => f,
                Err(e) => return fail(e),
            };
            let mut buf = vec![0u8; 1 << 16];
            loop {
                match f.read(&mut buf) {
                    Ok(0) => break,
                    Ok(n) => h.update(&buf[..n]),
                    Err(e) => return fail(e),
                }
            }
            ok(lua, out(lua, &h.finalize(), raw.unwrap_or(false))?)
        })?,
    )?;
    t.set(
        "hasher",
        lua.create_function(|lua, algo: String| match new_hasher(&algo) {
            Some(h) => ok(lua, Hasher { inner: Some(h) }),
            None => fail_msg(format!("nieznany algorytm: {algo}")),
        })?,
    )?;
    t.set("hash_algos", ALGOS.to_vec())?;
    Ok(())
}
