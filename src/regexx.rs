use crate::util::*;
use mlua::prelude::*;
use regex::bytes::{Captures, NoExpand, Regex, RegexBuilder};

pub struct Re {
    re: Regex,
    pattern: String,
}

/// init: pozycja początkowa jak w string.find (1-based, ujemna od końca) -> offset bajtowy 0-based.
fn start_offset(init: Option<i64>, len: usize) -> usize {
    let n = len as i64;
    let i = match init {
        None => 1,
        Some(i) if i > 0 => i,
        Some(i) if i < 0 => (n + i + 1).max(1),
        Some(_) => 1,
    };
    ((i - 1).max(0) as usize).min(len + 1).min(len)
}

fn caps_table(lua: &Lua, re: &Regex, caps: &Captures) -> LuaResult<LuaTable> {
    let t = lua.create_table()?;
    let whole = caps.get(0).unwrap();
    t.set("start", whole.start() + 1)?;
    t.set("finish", whole.end())?;
    t.set(0, lua.create_string(whole.as_bytes())?)?;
    let named = lua.create_table()?;
    for i in 1..caps.len() {
        match caps.get(i) {
            Some(m) => t.set(i, lua.create_string(m.as_bytes())?)?,
            None => t.set(i, false)?,
        }
    }
    for (i, name) in re.capture_names().enumerate() {
        if let (Some(n), Some(m)) = (name, caps.get(i)) {
            named.set(n, lua.create_string(m.as_bytes())?)?;
        }
    }
    t.set("named", named)?;
    Ok(t)
}

impl LuaUserData for Re {
    fn add_methods<M: LuaUserDataMethods<Self>>(m: &mut M) {
        m.add_method("pattern", |_, this, ()| Ok(this.pattern.clone()));
        m.add_method(
            "is_match",
            |_, this, (s, init): (LuaString, Option<i64>)| {
                let b = s.as_bytes();
                let off = start_offset(init, b.len());
                Ok(this.re.is_match_at(&b, off))
            },
        );
        // find(s, init) -> początek, koniec (1-based, włącznie) | nil
        m.add_method("find", |_, this, (s, init): (LuaString, Option<i64>)| {
            let b = s.as_bytes();
            let off = start_offset(init, b.len());
            Ok(match this.re.find_at(&b, off) {
                Some(m) => (Some(m.start() + 1), Some(m.end())),
                None => (None, None),
            })
        });
        // exec(s, init) -> {start, finish, [0]=całość, [1..]=grupy (false = brak), named={}} | nil
        m.add_method("exec", |lua, this, (s, init): (LuaString, Option<i64>)| {
            let b = s.as_bytes();
            let off = start_offset(init, b.len());
            match this.re.captures_at(&b, off) {
                Some(c) => Ok(Some(caps_table(lua, &this.re, &c)?)),
                None => Ok(None),
            }
        });
        // find_all(s, limit) -> lista tabel jak w exec (rozłączne dopasowania)
        m.add_method(
            "find_all",
            |lua, this, (s, limit): (LuaString, Option<usize>)| {
                let b = s.as_bytes();
                let out = lua.create_table()?;
                for (n, c) in this.re.captures_iter(&b).enumerate() {
                    if let Some(l) = limit {
                        if n >= l {
                            break;
                        }
                    }
                    out.push(caps_table(lua, &this.re, &c)?)?;
                }
                Ok(out)
            },
        );
        // replace(s, zamiennik, limit, dosłownie) -> nowy_napis, liczba_zamian
        // zamiennik: $1, ${nazwa}, $$ (chyba że dosłownie = true)
        m.add_method(
            "replace",
            |lua, this, (s, rep, limit, literal): (LuaString, LuaString, Option<usize>, Option<bool>)| {
                let b = s.as_bytes();
                let lim = limit.unwrap_or(0);
                let count = {
                    let it = this.re.find_iter(&b);
                    if lim == 0 { it.count() } else { it.take(lim).count() }
                };
                let out = if literal.unwrap_or(false) {
                    this.re.replacen(&b, lim, NoExpand(&rep.as_bytes()[..]))
                } else {
                    this.re.replacen(&b, lim, &rep.as_bytes()[..])
                };
                Ok((lua.create_string(&out[..])?, count))
            },
        );
        // split(s, limit) -> lista kawałków
        m.add_method(
            "split",
            |lua, this, (s, limit): (LuaString, Option<usize>)| {
                let b = s.as_bytes();
                let out = lua.create_table()?;
                match limit {
                    Some(l) if l > 0 => {
                        for p in this.re.splitn(&b, l) {
                            out.push(lua.create_string(p)?)?;
                        }
                    }
                    _ => {
                        for p in this.re.split(&b) {
                            out.push(lua.create_string(p)?)?;
                        }
                    }
                }
                Ok(out)
            },
        );
        // groups() -> {count = n, names = {[i] = "nazwa"}}
        m.add_method("groups", |lua, this, ()| {
            let t = lua.create_table()?;
            t.set("count", this.re.captures_len() - 1)?;
            let names = lua.create_table()?;
            for (i, n) in this.re.capture_names().enumerate() {
                if let Some(n) = n {
                    names.set(i, n)?;
                }
            }
            t.set("names", names)?;
            Ok(t)
        });
    }
}

/// regex_new(wzorzec, flagi) -> Re | nil, msg.  flagi: i (ignoruj wielkość), m (wielolinijkowy ^$),
/// s (kropka łapie \n), x (rozszerzony), U (zamień zachłanność), u (wyłącz Unicode)
fn regex_new(lua: &Lua, (pat, flags): (LuaString, Option<String>)) -> Ret {
    let p = String::from_utf8_lossy(&pat.as_bytes()).into_owned();
    let mut b = RegexBuilder::new(&p);
    for c in flags.unwrap_or_default().chars() {
        match c {
            'i' => {
                b.case_insensitive(true);
            }
            'm' => {
                b.multi_line(true);
            }
            's' => {
                b.dot_matches_new_line(true);
            }
            'x' => {
                b.ignore_whitespace(true);
            }
            'U' => {
                b.swap_greed(true);
            }
            'u' => {
                b.unicode(false);
            }
            _ => return fail_msg(format!("nieznana flaga regex: '{c}'")),
        }
    }
    match b.build() {
        Ok(re) => ok(lua, Re { re, pattern: p }),
        Err(e) => fail_msg(e.to_string()),
    }
}

pub fn register(lua: &Lua, t: &LuaTable) -> LuaResult<()> {
    t.set("regex_new", lua.create_function(regex_new)?)?;
    Ok(())
}
