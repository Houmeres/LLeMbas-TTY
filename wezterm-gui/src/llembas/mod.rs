//! LLeMbas TTY: the part of LLeMbas that the terminal itself draws.
//!
//! The LLeMbas layer is Lua (`llembas/lua/`, built in by `config::llembas`).
//! What Lua cannot do is draw on a pane or take its keys, and that is here:
//!
//! - [`ask`]: the ask line, in place of the shell's own line;
//! - [`lua`]: `wezterm.llembas`, through which the layer asks for it;
//! - [`state`]: what the layer said is on, and what outlives one pane.
//!
//! What is decided about a line of text (the editor, the input line as read
//! from the screen, history, suggestions, colours) is the crate
//! `llembas-line`, which knows nothing of a window and is where the tests
//! are. The files here are the thin part between it and the terminal.
//!
//! Nothing here starts a process, reads a pane or writes a file until the
//! layer asks, and the layer asks only when the person pressed a key.

pub mod ask;
pub mod lua;
pub mod state;
