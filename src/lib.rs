mod fsx;
mod procx;
mod sysx;
mod util;

use mlua::prelude::*;

#[mlua::lua_module(name = "legendaryos_core")]
fn legendaryos_core(lua: &Lua) -> LuaResult<LuaTable> {
    let t = lua.create_table()?;
    t.set("version", env!("CARGO_PKG_VERSION"))?;
    fsx::register(lua, &t)?;
    sysx::register(lua, &t)?;
    procx::register(lua, &t)?;
    Ok(t)
}
