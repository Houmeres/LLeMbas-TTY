//! LLeMbas TTY: the part of LLeMbas that the terminal itself draws.
//!
//! The LLeMbas layer is Lua (`llembas/lua/`, built in by `config::llembas`).
//! What Lua cannot do is draw on a pane or take its keys, and that is here:
//!
//! - [`ask`]: the ask line, in place of the shell's own line;
//! - [`decorate`]: what is drawn on the shell's input line when a pane is
//!   painted - the suggestion after the cursor, the colours of the command
//!   line, a word from the terminal - and the key that takes a suggestion;
//! - [`record`]: remembering a command that ran, for the suggestions;
//! - [`complete`]: asking LLeMbas for the rest of a line;
//! - [`lua`]: `wezterm.llembas`, through which the layer asks for it;
//! - [`state`]: what the layer said is on, and what outlives one pane.
//!
//! What is decided about a line of text (the editor, the input line as read
//! from the screen, history, suggestions, colours) is the crate
//! `llembas-line`, which knows nothing of a window and is where the tests
//! are. The files here are the thin part between it and the terminal.
//!
//! Nothing here starts a process, reads a pane or writes a file until the
//! layer said what is on. With nothing on (no layer, or a terminal started
//! with `--skip-config`) a pane is painted exactly as upstream paints it.

pub mod ask;
pub mod complete;
pub mod decorate;
pub mod lua;
pub mod record;
pub mod state;
