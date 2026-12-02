mod fsx;
mod hashx;
mod inotifyx;
mod pollx;
mod procx;
mod ptyx;
mod regexx;
mod sysx;
mod timex;
mod util;

use mlua::prelude::*;

/// Buduje tablicę `legendaryos.core` (wspólne dla modułu `.so` i testów jednostkowych).
pub fn init(lua: &Lua) -> LuaResult<LuaTable> {
    let t = lua.create_table()?;
    t.set("version", env!("CARGO_PKG_VERSION"))?;
    fsx::register(lua, &t)?;
    sysx::register(lua, &t)?;
    procx::register(lua, &t)?;
    pollx::register(lua, &t)?;
    ptyx::register(lua, &t)?;
    inotifyx::register(lua, &t)?;
    timex::register(lua, &t)?;
    regexx::register(lua, &t)?;
    hashx::register(lua, &t)?;
    Ok(t)
}

#[cfg(feature = "module")]
#[mlua::lua_module(name = "legendaryos_core")]
fn legendaryos_core(lua: &Lua) -> LuaResult<LuaTable> {
    init(lua)
}

#[cfg(test)]
mod tests;
