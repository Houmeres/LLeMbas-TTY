//! LLeMbas TERM: the LLeMbas layer, built into the binary.
//!
//! The layer is Lua (`llembas/lua/` at the top of the repository). It is
//! compiled in as text and offered to every Lua context through
//! `package.preload`, so that a configuration file can say
//! `require('llembas').apply(config)`. With no configuration file at all,
//! `DEFAULT_CONFIG` is evaluated instead (see `Config::try_builtin`).
//!
//! Nothing here runs the layer: a module is only evaluated when it is
//! required.

use anyhow::Context;
use mlua::{Lua, Table};

/// The configuration used when the person has no configuration file.
pub const DEFAULT_CONFIG: &str = include_str!("../../llembas/lua/default-config.lua");

/// Module name as given to `require`, and its source.
const MODULES: &[(&str, &str)] = &[
    (
        "llembas",
        include_str!("../../llembas/lua/llembas/init.lua"),
    ),
    (
        "llembas.core",
        include_str!("../../llembas/lua/llembas/core.lua"),
    ),
];

pub fn register(lua: &Lua) -> anyhow::Result<()> {
    let package: Table = lua.globals().get("package").context("get _G.package")?;
    let preload: Table = package.get("preload").context("get package.preload")?;
    for (name, source) in MODULES {
        let loader = lua
            .load(*source)
            .set_name(format!("=llembas-term/{}.lua", name))
            .into_function()
            .with_context(|| format!("compiling the built-in module {}", name))?;
        preload
            .set(*name, loader)
            .with_context(|| format!("registering the built-in module {}", name))?;
    }
    Ok(())
}
