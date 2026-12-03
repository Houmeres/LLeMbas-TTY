//! LLeMbas TERM: `wezterm.llembas`, through which the Lua layer asks the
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

    // configure { suggestions =, highlight =, ai_complete =, cli =, ac_model =,
    //             ac_timeout_ms =, history =, history_max =, colors = { … } }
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
                ac_model: table
                    .get::<_, Option<String>>("ac_model")?
                    .unwrap_or_default()
                    .chars()
                    .filter(|c| !c.is_control())
                    .take(128)
                    .collect(),
                ac_timeout_ms: table.get::<_, Option<u64>>("ac_timeout_ms")?.unwrap_or(0),
                ac_debug: table.get::<_, Option<bool>>("ac_debug")?.unwrap_or(false),
                input_mark: table.get::<_, Option<bool>>("input_mark")?.unwrap_or(false),
                history: table.get::<_, Option<bool>>("history")?.unwrap_or(false),
                history_max: table.get::<_, Option<usize>>("history_max")?.unwrap_or(0),
                colors: colors(table.get::<_, Option<Table>>("colors")?)?,
            };
            let old = state::options();
            if options != old {
                // another model, another engine: a line may be asked about
                // again; and the first answer after such a change may take
                // longer (the model may have to be loaded)
                let cold = (options.ai_complete && !old.ai_complete)
                    || options.ac_model != old.ac_model
                    || options.cli != old.cli;
                super::complete::forget_answers(cold);
                state::set_options(options);
            }
            Ok(())
        })?,
    )?;

    // configure_pane(pane id, { suggestions =, highlight =, ai_complete =,
    //                          ac_model =, input_mark = }): what is on in one
    // pane, by the settings of its own directory. Wins over `configure` there.
    module.set(
        "configure_pane",
        lua.create_function(|_, (pane_id, table): (usize, Table)| {
            let switches = state::PaneSwitches {
                suggestions: table
                    .get::<_, Option<bool>>("suggestions")?
                    .unwrap_or(false),
                highlight: table.get::<_, Option<bool>>("highlight")?.unwrap_or(false),
                ai_complete: table
                    .get::<_, Option<bool>>("ai_complete")?
                    .unwrap_or(false),
                ac_model: table
                    .get::<_, Option<String>>("ac_model")?
                    .unwrap_or_default()
                    .chars()
                    .filter(|c| !c.is_control())
                    .take(128)
                    .collect(),
                input_mark: table.get::<_, Option<bool>>("input_mark")?.unwrap_or(false),
            };
            let on = switches.ai_complete;
            let model = switches.ac_model.clone();
            if let Some(old) = state::set_pane_switches(pane_id, switches) {
                // another model, or autocomplete just switched on: a line may
                // be asked about again, and the first answer may take longer
                let cold = match old {
                    Some(old) => (on && !old.ai_complete) || model != old.ac_model,
                    None => false,
                };
                if cold {
                    super::complete::forget_answers(true);
                }
            }
            Ok(())
        })?,
    )?;

    // ask_line(window, pane, { prefix =, event =, text = }): turn the pane's
    // line into the ask line, or back when it is one already; `text` stands
    // on it at once (a question given back). The line the person sends comes
    // back as the event, with the window, the pane and the line.
    module.set(
        "ask_line",
        lua.create_function(
            |_, (window, pane, table): (UserDataRef<GuiWin>, UserDataRef<MuxPane>, Table)| {
                let args = super::ask::AskArgs {
                    prefix: table
                        .get::<_, Option<String>>("prefix")?
                        .unwrap_or_default(),
                    event: table.get::<_, String>("event")?,
                    text: table
                        .get::<_, Option<String>>("text")?
                        .unwrap_or_default()
                        .chars()
                        .filter(|c| !c.is_control() || *c == '\n')
                        .take(16 * 1024)
                        .collect(),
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

    // ask_active(pane id): is the line of this pane the ask line now?
    module.set(
        "ask_active",
        lua.create_function(|_, pane_id: usize| Ok(state::asking(pane_id)))?,
    )?;

    // ask_prefix(window, pane, prefix): what stands before the question on the
    // ask line of this pane, changed while it is there (another model or mode
    // was chosen). Nothing happens for a pane without an ask line.
    module.set(
        "ask_prefix",
        lua.create_function(
            |_, (window, pane, prefix): (UserDataRef<GuiWin>, UserDataRef<MuxPane>, String)| {
                let pane_id = pane.0;
                let prefix: String = prefix
                    .chars()
                    .filter(|c| !c.is_control())
                    .take(200)
                    .collect();
                window
                    .window
                    .notify(TermWindowNotif::Apply(Box::new(move |term_window| {
                        super::ask::set_prefix(term_window, pane_id, prefix);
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

    // hint(pane id, text or nil, gentle, source pane id or nil): a word that
    // stands at the cursor's row of the pane until it is taken away (nil), or
    // until the pane it tells of (the display) is gone. Drawn, never written.
    module.set(
        "hint",
        lua.create_function(
            |_,
             (pane_id, text, gentle, source): (
                usize,
                Option<String>,
                Option<bool>,
                Option<usize>,
            )| {
                let text: String = text
                    .unwrap_or_default()
                    .chars()
                    .filter(|c| !c.is_control())
                    .take(200)
                    .collect();
                let hint = if text.trim().is_empty() {
                    None
                } else {
                    Some(state::Hint {
                        text,
                        gentle: gentle.unwrap_or(false),
                        source,
                    })
                };
                state::set_hint(pane_id, hint);
                if Mux::try_get().is_some() {
                    Mux::notify_from_any_thread(MuxNotification::PaneOutput(pane_id));
                }
                Ok(true)
            },
        )?,
    )?;

    // status(pane id, id or nil, seq, state, directory or nil): where the
    // shell of a pane stands, as its status record said; nil when the layer
    // no longer follows it. With a directory the terminal writes the pane's
    // input mark there; without one it only knows whether the shell is at
    // its prompt (a suggestion is drawn and taken only then).
    module.set(
        "status",
        lua.create_function(
            |_,
             (pane_id, id, seq, state_name, dir): (
                usize,
                Option<String>,
                Option<u64>,
                Option<String>,
                Option<String>,
            )| {
                let status = match (id, seq) {
                    (Some(id), Some(seq)) if llembas_line::mark::valid_id(&id) => {
                        Some(state::PaneStatus {
                            id,
                            seq,
                            prompt: state_name.as_deref() == Some("prompt"),
                            dir: dir
                                .filter(|dir| dir.starts_with('/'))
                                .map(std::path::PathBuf::from),
                        })
                    }
                    _ => None,
                };
                state::set_status(pane_id, status);
                if Mux::try_get().is_some() {
                    Mux::notify_from_any_thread(MuxNotification::PaneOutput(pane_id));
                }
                Ok(true)
            },
        )?,
    )?;

    // complete_status(): the terminal's side of the AI's autocomplete in
    // words - the engine and the model it would use, the last attempts and
    // what each gave. Lines of plain text.
    module.set(
        "complete_status",
        lua.create_function(|_, _: ()| Ok(super::complete::status()))?,
    )?;

    // data_dir(): the terminal's own data directory, the person's alone.
    module.set(
        "data_dir",
        lua.create_function(|_, _: ()| Ok(config::DATA_DIR.to_string_lossy().into_owned()))?,
    )?;

    // real_path(path): a path with its links followed, as the system names
    // the program of a running process; nil when there is no such file. The
    // layer compares it with the program in front of a pane.
    module.set(
        "real_path",
        lua.create_function(|_, path: String| {
            Ok(std::fs::canonicalize(&path)
                .ok()
                .map(|real| real.to_string_lossy().into_owned()))
        })?,
    )?;

    // local_dir(pane): the pane's directory when its shell is on this
    // machine (a pane of the local domain whose shell reported a directory
    // of this host); nil otherwise. The one answer the layer and the drawing
    // both go by.
    module.set(
        "local_dir",
        lua.create_function(|_, pane: UserDataRef<MuxPane>| {
            let pane = match Mux::try_get().and_then(|mux| mux.get_pane(pane.0)) {
                Some(pane) => pane,
                None => return Ok(None),
            };
            Ok(super::decorate::local_dir(&pane))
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
