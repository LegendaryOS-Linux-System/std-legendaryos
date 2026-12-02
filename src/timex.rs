use crate::util::*;
use mlua::prelude::*;
use std::ffi::{CStr, CString};

extern "C" {
    fn tzset();
}

fn tm_from(ts: i64, utc: bool) -> Option<libc::tm> {
    let t = ts as libc::time_t;
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    let r = unsafe {
        if utc {
            libc::gmtime_r(&t, &mut tm)
        } else {
            tzset();
            libc::localtime_r(&t, &mut tm)
        }
    };
    if r.is_null() {
        None
    } else {
        Some(tm)
    }
}

fn fmt_tm(fmt: &[u8], tm: &libc::tm) -> Option<Vec<u8>> {
    let cfmt = CString::new(fmt).ok()?;
    if fmt.is_empty() {
        return Some(Vec::new());
    }
    for size in [256usize, 2048, 16384, 131072] {
        let mut buf = vec![0u8; size];
        let n = unsafe {
            libc::strftime(
                buf.as_mut_ptr() as *mut libc::c_char,
                size,
                cfmt.as_ptr(),
                tm,
            )
        };
        if n > 0 {
            buf.truncate(n);
            return Some(buf);
        }
    }
    Some(Vec::new())
}

fn tm_table(lua: &Lua, tm: &libc::tm) -> LuaResult<LuaTable> {
    let t = lua.create_table()?;
    t.set("year", tm.tm_year as i64 + 1900)?;
    t.set("month", tm.tm_mon + 1)?;
    t.set("day", tm.tm_mday)?;
    t.set("hour", tm.tm_hour)?;
    t.set("min", tm.tm_min)?;
    t.set("sec", tm.tm_sec)?;
    t.set("wday", tm.tm_wday + 1)?; // 1 = niedziela (jak w os.date)
    t.set("yday", tm.tm_yday + 1)?;
    t.set("isdst", tm.tm_isdst > 0)?;
    t.set("gmtoff", tm.tm_gmtoff as i64)?;
    if !tm.tm_zone.is_null() {
        let z = unsafe { CStr::from_ptr(tm.tm_zone) };
        t.set("zone", lua.create_string(z.to_bytes())?)?;
    }
    Ok(t)
}

fn blank_tm() -> libc::tm {
    let mut tm: libc::tm = unsafe { std::mem::zeroed() };
    tm.tm_year = 70;
    tm.tm_mon = 0;
    tm.tm_mday = 1;
    tm.tm_isdst = -1;
    tm
}

fn to_epoch(tm: &mut libc::tm, utc: bool) -> Option<i64> {
    let r = unsafe {
        if utc {
            libc::timegm(tm)
        } else {
            tzset();
            tm.tm_isdst = -1;
            libc::mktime(tm)
        }
    };
    if r == -1 && !(tm.tm_year == 69 && tm.tm_mon == 11 && tm.tm_mday == 31) {
        None
    } else {
        Some(r as i64)
    }
}

/// Rdzeń funkcji czasu — wydzielony, żeby dało się testować bez Lua.
pub fn strftime_ts(fmt: &[u8], ts: i64, utc: bool) -> Option<Vec<u8>> {
    let tm = tm_from(ts, utc)?;
    fmt_tm(fmt, &tm)
}

pub fn register(lua: &Lua, t: &LuaTable) -> LuaResult<()> {
    // strftime(fmt, ts, utc) -> napis
    t.set(
        "strftime",
        lua.create_function(
            |lua, (fmt, ts, utc): (LuaString, f64, Option<bool>)| match strftime_ts(
                &fmt.as_bytes(),
                ts.floor() as i64,
                utc.unwrap_or(false),
            ) {
                Some(v) => ok(lua, lua.create_string(&v)?),
                None => fail_msg("strftime: niepoprawny format lub czas"),
            },
        )?,
    )?;
    // strptime(napis, fmt, utc) -> ts, liczba_niesparsowanych_bajtów | nil, msg
    t.set(
        "strptime",
        lua.create_function(
            |_lua, (s, fmt, utc): (LuaString, LuaString, Option<bool>)| {
                let cs = match CString::new(s.as_bytes().to_vec()) {
                    Ok(c) => c,
                    Err(_) => return fail_msg("strptime: napis zawiera NUL"),
                };
                let cf = match CString::new(fmt.as_bytes().to_vec()) {
                    Ok(c) => c,
                    Err(_) => return fail_msg("strptime: format zawiera NUL"),
                };
                let mut tm = blank_tm();
                let end = unsafe { libc::strptime(cs.as_ptr(), cf.as_ptr(), &mut tm) };
                if end.is_null() {
                    return fail_msg("napis nie pasuje do formatu");
                }
                let rest = cs.as_bytes().len() - (end as usize - cs.as_ptr() as usize);
                let has_z = fmt.as_bytes().windows(2).any(|w| w == b"%z");
                let off = tm.tm_gmtoff as i64; // timegm() zeruje to pole, więc zapamiętujemy przed
                let ts = if has_z {
                    to_epoch(&mut tm, true).map(|t| t - off)
                } else {
                    to_epoch(&mut tm, utc.unwrap_or(false))
                };
                match ts {
                    Some(t) => Ok((LuaValue::Integer(t), Some(rest.to_string()), None)),
                    None => fail_msg("czas poza zakresem"),
                }
            },
        )?,
    )?;
    // fields(ts, utc) -> tabela {year,month,day,hour,min,sec,wday,yday,isdst,gmtoff,zone}
    t.set(
        "time_fields",
        lua.create_function(|lua, (ts, utc): (f64, Option<bool>)| {
            match tm_from(ts.floor() as i64, utc.unwrap_or(false)) {
                Some(tm) => ok(lua, tm_table(lua, &tm)?),
                None => fail_msg("czas poza zakresem"),
            }
        })?,
    )?;
    // make({year,month,day,hour,min,sec}, utc) -> ts (znormalizowane, np. month=13 -> następny rok)
    t.set(
        "time_make",
        lua.create_function(|lua, (f, utc): (LuaTable, Option<bool>)| {
            let g =
                |k: &str, d: i64| -> LuaResult<i64> { Ok(f.get::<Option<i64>>(k)?.unwrap_or(d)) };
            let mut tm = blank_tm();
            tm.tm_year = (g("year", 1970)? - 1900) as i32;
            tm.tm_mon = (g("month", 1)? - 1) as i32;
            tm.tm_mday = g("day", 1)? as i32;
            tm.tm_hour = g("hour", 0)? as i32;
            tm.tm_min = g("min", 0)? as i32;
            tm.tm_sec = g("sec", 0)? as i32;
            match to_epoch(&mut tm, utc.unwrap_or(false)) {
                Some(t) => ok(lua, t),
                None => fail_msg("czas poza zakresem"),
            }
        })?,
    )?;
    Ok(())
}
