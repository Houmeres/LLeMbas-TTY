//! LLeMbas TERM: what the terminal decides about a line of text, with no
//! terminal in it.
//!
//! - [`editor`]: the ask line's own small line editor, and how it fits a row.
//! - [`zone`]: the shell's input line, read from the cells of the screen.
//! - [`history`]: the terminal's own history of commands it saw run.
//! - [`mark`]: the input mark, by which LLeMbas knows a prompt is empty.
//! - [`migrate`]: what is carried over from the terminal's earlier name.
//! - [`secret`]: whether a command line looks as if it holds a secret - such
//!   a line is not sent for a completion and not kept in the history.
//! - [`suggest`]: what is offered after the cursor, and how much a key takes.
//! - [`tokens`]: the parts of a shell command line, for its colours.
//! - [`complete`]: asking LLeMbas for the rest of a line - whether to, how the
//!   engine is run, and what is remembered of it for the person.
//!
//! Everything takes plain values and returns plain values. Text that came
//! from a pane, a file or a model is text here and nothing else: it is never
//! run, and nothing in it survives that could act on a terminal.

pub mod complete;
pub mod editor;
pub mod history;
pub mod mark;
pub mod migrate;
pub mod secret;
pub mod suggest;
pub mod tokens;
pub mod zone;
