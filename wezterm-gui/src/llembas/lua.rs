//! LLeMbas TTY: `wezterm.llembas`, through which the Lua layer asks the
//! terminal for what only the terminal can draw. The layer looks for each
//! function before calling it, so a function added here later is simply not
//! used by an older layer, and a layer run where this is missing (the mux
//! server, the tests) does without.

use super::state::{self, Color, Colors, Options};
use crate::scripting::guiwin::GuiWin;
use crate::termwindow::TermWindowNotif;
use config::lua::get_or_create_sub_module;
use mlua::{Lua, Table, UserDataRef, Value};
use mux::{Mux, MuxNotification};
use mux_lua::MuxPane;
use std::time::Duration;
use termwiz::color::ColorAttribute;
use window::WindowOps;

/// A colour as the layer gives it: a number of the palette, `'#rrggbb'`, or
/// false for none. Anything else is none: the layer has checked it already.
fn color(value: Value) -> Color {
    match value {
        Value::Integer(n) if (0..=255).contains(&n) => Some(ColorAttribute::PaletteIndex(n as u8)),
        Value::Number(n) if n >= 0.0 && n <= 255.0 => Some(ColorAttribute::PaletteIndex(n as u8)),
        Value::String(s) => {
            let s = s.to_str().ok()?;
            let hex = s.strip_prefix('#')?;
            if hex.len() != 6 || !hex.is_ascii() {
                return None;
            }
            let r = u8::from_str_radix(&hex[0..2], 16).ok()?;
            let g = u8::from_str_radix(&hex[2..4], 16).ok()?;
            let b = u8::from_str_radix(&hex[4..6], 16).ok()?;
            Some(ColorAttribute::TrueColorWithDefaultFallback(
                (r, g, b).into(),
            ))
        }
        _ => None,
    }
}

fn colors(table: Option<Table>) -> mlua::Result<Colors> {
    let table = match table {
        Some(table) => table,
        None => return Ok(Colors::default()),
    };
    Ok(Colors {
        prefix: color(table.get("prefix")?),
        ghost: color(table.get("ghost")?),
        notice: color(table.get("notice")?),
        command: color(table.get("command")?),
        unknown: color(table.get("unknown")?),
        option: color(table.get("option")?),
        string: color(table.get("string")?),
        variable: color(table.get("variable")?),
        operator: color(table.get("operator")?),
        comment: color(table.get("comment")?),
        path: color(table.get("path")?),
    })
}

pub fn register(lua: &Lua) -> anyhow::Result<()> {
    let module = get_or_create_sub_module(lua, "llembas")?;

    // configure { suggestions =, highlight =, ai_complete =, cli =, history =,
    //             history_max =, colors = { … } }
    module.set(
        "configure",
        lua.create_function(|_, table: Table| {
            let options = Options {
                suggestions: table
                    .get::<_, Option<bool>>("suggestions")?
                    .unwrap_or(false),
                highlight: table.get::<_, Option<bool>>("highlight")?.unwrap_or(false),
                ai_complete: table
                    .get::<_, Option<bool>>("ai_complete")?
                    .unwrap_or(false),
                cli: table.get::<_, Option<String>>("cli")?.unwrap_or_default(),
                history: table.get::<_, Option<bool>>("history")?.unwrap_or(false),
                history_max: table.get::<_, Option<usize>>("history_max")?.unwrap_or(0),
                colors: colors(table.get::<_, Option<Table>>("colors")?)?,
            };
            state::set_options(options);
            Ok(())
        })?,
    )?;

    // ask_line(window, pane, { prefix =, event = }): turn the pane's line into
    // the ask line, or back when it is one already. The line the person sends
    // comes back as the event, with the window, the pane and the line.
    module.set(
        "ask_line",
        lua.create_function(
            |_, (window, pane, table): (UserDataRef<GuiWin>, UserDataRef<MuxPane>, Table)| {
                let args = super::ask::AskArgs {
                    prefix: table
                        .get::<_, Option<String>>("prefix")?
                        .unwrap_or_default(),
                    event: table.get::<_, String>("event")?,
                };
                let pane_id = pane.0;
                window
                    .window
                    .notify(TermWindowNotif::Apply(Box::new(move |term_window| {
                        super::ask::toggle(term_window, pane_id, args);
                    })));
                Ok(true)
            },
        )?,
    )?;

    // notice(pane, text): a word for the person at the cursor's row of the
    // pane, for a moment. It takes no key and nothing has to be dismissed.
    module.set(
        "notice",
        lua.create_function(|_, (pane, text): (UserDataRef<MuxPane>, String)| {
            let pane_id = pane.0;
            let text: String = text.chars().filter(|c| !c.is_control()).take(200).collect();
            state::set_notice(pane_id, text);
            Mux::notify_from_any_thread(MuxNotification::PaneOutput(pane_id));
            // and the pane is drawn again when its time is over
            promise::spawn::spawn(async move {
                smol::Timer::after(state::NOTICE_TIME + Duration::from_millis(50)).await;
                state::changed();
                Mux::notify_from_any_thread(MuxNotification::PaneOutput(pane_id));
            })
            .detach();
            Ok(true)
        })?,
    )?;

    // set_private(pane id, on): a private pane's commands are not remembered
    // and nothing of it is sent to LLeMbas for a completion.
    module.set(
        "set_private",
        lua.create_function(|_, (pane_id, on): (usize, bool)| {
            state::set_private(pane_id, on);
            Ok(())
        })?,
    )?;

    // command_ended(pane, exit status or -1, directory): the shell said that a
    // command ended in this pane. The terminal remembers it for its suggestions.
    module.set(
        "command_ended",
        lua.create_function(
            |_, (pane, exit, cwd): (UserDataRef<MuxPane>, i64, Option<String>)| {
                let exit = if (0..=255).contains(&exit) {
                    exit as i32
                } else {
                    llembas_line::history::NO_EXIT
                };
                let cwd: String = cwd
                    .unwrap_or_default()
                    .chars()
                    .filter(|c| !c.is_control())
                    .take(1024)
                    .collect();
                super::record::command_ended(pane.0, exit, cwd);
                Ok(())
            },
        )?,
    )?;

    // clear_history(): forget every command the terminal remembered.
    module.set(
        "clear_history",
        lua.create_function(|_, _: ()| {
            state::history_clear();
            Ok(())
        })?,
    )?;

    Ok(())
}
