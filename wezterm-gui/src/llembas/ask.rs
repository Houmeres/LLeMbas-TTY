//! LLeMbas TERM: the ask line.
//!
//! The person presses the ask key at their prompt and the line they are on
//! becomes a line for a question to LLeMbas, in its place: the row of the
//! cursor shows `llembas <model> · <mode> › ` and what they type. Enter sends
//! the question (to the layer, as an event); Escape, or the key again, leaves
//! it. The shell's own line is as it was before: nothing typed here is ever
//! sent to the shell, and nothing is written to the pane.
//!
//! It is an overlay over the pane, as the terminal's own search and quick
//! select are (`overlay/quickselect.rs` is the model for this file): while it
//! is there the terminal gives the keys to it and draws the pane through it.
//! It draws the pane's own lines, with the one row replaced. The editing is
//! `llembas_line::editor`, which is where its tests are.

use super::state;
use crate::scripting::guiwin::GuiWin;
use crate::termwindow::TermWindow;
use config::keyassignment::ScrollbackEraseMode;
use llembas_line::editor::{self, Key, LineEditor, Outcome};
use mux::domain::DomainId;
use mux::pane::{CachePolicy, ForEachPaneLogicalLine, LogicalLine, Pane, PaneId, WithPaneLines};
use mux::renderable::*;
use mux::Mux;
use mux_lua::MuxPane;
use parking_lot::{MappedMutexGuard, Mutex, MutexGuard};
use rangeset::RangeSet;
use std::ops::Range;
use std::rc::Rc;
use std::sync::Arc;
use termwiz::cell::CellAttributes;
use termwiz::surface::{CursorShape, CursorVisibility, SequenceNo, SEQ_ZERO};
use url::Url;
use wezterm_term::color::ColorPalette;
use wezterm_term::{
    Clipboard, Intensity, KeyCode, KeyModifiers, Line, MouseEvent, StableRowIndex, TerminalSize,
};
use window::WindowOps;

/// What the layer asks for.
pub struct AskArgs {
    /// What stands before the question: the model and mode that will answer.
    pub prefix: String,
    /// The event the question comes back as.
    pub event: String,
    /// What stands on the line when it opens: a question given back (its
    /// display could not take it). Usually empty.
    pub text: String,
}

pub struct AskOverlay {
    delegate: Arc<dyn Pane>,
    state: Mutex<AskState>,
    /// What is written to this pane goes nowhere: the shell under it gets
    /// nothing while the ask line is there.
    sink: Mutex<std::io::Sink>,
}

struct AskState {
    editor: LineEditor,
    prefix: String,
    event: String,
    window: ::window::Window,
    gui_win: GuiWin,
    /// Sent or left: further keys do nothing while the overlay goes away.
    done: bool,
    /// Which ask line of the pane this is (`state::ask_opened`).
    opened: u64,
}

/// The columns a character takes.
fn char_width(c: char) -> usize {
    let mut buf = [0u8; 4];
    wezterm_term::unicode_column_width(c.encode_utf8(&mut buf), None)
}

/// A key of the terminal as the editor knows it; `None` for a key that means
/// nothing on the ask line.
fn map_key(key: KeyCode, mods: KeyModifiers) -> Option<Key> {
    let none = mods == KeyModifiers::NONE || mods == KeyModifiers::SHIFT;
    let ctrl = mods == KeyModifiers::CTRL;
    let alt = mods == KeyModifiers::ALT;
    match key {
        KeyCode::Char(c) if ctrl => match c.to_ascii_lowercase() {
            'a' => Some(Key::Home),
            'e' => Some(Key::End),
            'b' => Some(Key::Left),
            'f' => Some(Key::Right),
            'h' => Some(Key::Backspace),
            'd' => Some(Key::Delete),
            'w' => Some(Key::DeleteWordLeft),
            'u' => Some(Key::DeleteToStart),
            'k' => Some(Key::DeleteToEnd),
            'p' => Some(Key::Up),
            'n' => Some(Key::Down),
            'j' | 'm' => Some(Key::Enter),
            'c' | 'g' => Some(Key::Cancel),
            _ => None,
        },
        KeyCode::Char(c) if alt => match c.to_ascii_lowercase() {
            'b' => Some(Key::WordLeft),
            'f' => Some(Key::WordRight),
            'd' => Some(Key::DeleteWordRight),
            '\u{7f}' | '\u{8}' => Some(Key::DeleteWordLeft),
            _ => None,
        },
        KeyCode::Char('\r') | KeyCode::Char('\n') if none => Some(Key::Enter),
        KeyCode::Char('\u{1b}') => Some(Key::Cancel),
        KeyCode::Char('\u{7f}') | KeyCode::Char('\u{8}') if none => Some(Key::Backspace),
        KeyCode::Char(c) if none => Some(Key::Char(c)),
        KeyCode::Enter if none => Some(Key::Enter),
        KeyCode::Escape => Some(Key::Cancel),
        KeyCode::Backspace if alt || ctrl => Some(Key::DeleteWordLeft),
        KeyCode::Backspace => Some(Key::Backspace),
        KeyCode::Delete if alt || ctrl => Some(Key::DeleteWordRight),
        KeyCode::Delete => Some(Key::Delete),
        KeyCode::LeftArrow if alt || ctrl => Some(Key::WordLeft),
        KeyCode::LeftArrow => Some(Key::Left),
        KeyCode::RightArrow if alt || ctrl => Some(Key::WordRight),
        KeyCode::RightArrow => Some(Key::Right),
        KeyCode::UpArrow => Some(Key::Up),
        KeyCode::DownArrow => Some(Key::Down),
        KeyCode::Home => Some(Key::Home),
        KeyCode::End => Some(Key::End),
        _ => None,
    }
}

/// The ask key: turn the pane's line into the ask line, or back when it is
/// one already.
pub fn toggle(term_window: &mut TermWindow, pane_id: PaneId, args: AskArgs) {
    let window = match term_window.window.clone() {
        Some(window) => window,
        None => return,
    };
    let existing = term_window
        .pane_state(pane_id)
        .overlay
        .as_ref()
        .map(|overlay| overlay.pane.clone());
    if let Some(existing) = existing {
        // The key again leaves the ask line. Another overlay (search, copy
        // mode) keeps the pane: it was asked for first.
        if let Some(ask) = existing.downcast_ref::<AskOverlay>() {
            ask.state.lock().close(pane_id);
        }
        return;
    }
    let pane = match Mux::get().get_pane(pane_id) {
        Some(pane) => pane,
        None => return,
    };

    // The line is drawn at the cursor: the pane shows its end, not its past.
    let dims = pane.get_dimensions();
    term_window.set_viewport(pane_id, None, dims);

    let mut editor = LineEditor::new(&state::questions());
    if !args.text.is_empty() {
        let _ = editor.insert_text(&args.text);
    }
    let overlay: Arc<dyn Pane> = Arc::new(AskOverlay {
        delegate: pane,
        state: Mutex::new(AskState {
            editor,
            prefix: args.prefix,
            event: args.event,
            window: window.clone(),
            gui_win: GuiWin::new(term_window),
            done: false,
            opened: state::ask_opened(pane_id),
        }),
        sink: Mutex::new(std::io::sink()),
    });
    term_window.assign_overlay_for_pane(pane_id, overlay);
    window.invalidate();
}

/// Another model or mode was chosen while the ask line is there: what stands
/// before the question says so at once. Nothing happens for a pane without one.
pub fn set_prefix(term_window: &mut TermWindow, pane_id: PaneId, prefix: String) {
    let existing = term_window
        .pane_state(pane_id)
        .overlay
        .as_ref()
        .map(|overlay| overlay.pane.clone());
    if let Some(ask) = existing
        .as_ref()
        .and_then(|pane| pane.downcast_ref::<AskOverlay>())
    {
        ask.state.lock().prefix = prefix;
        if let Some(window) = term_window.window.as_ref() {
            window.invalidate();
        }
    }
}

impl Drop for AskOverlay {
    fn drop(&mut self) {
        state::ask_closed(self.delegate.pane_id(), self.state.lock().opened);
    }
}

/// Hand the question to the layer: the event, with the window, the pane and
/// the line, as a one-line prompt of the terminal hands its line over
/// (`overlay/prompt.rs`).
fn emit(name: String, window: GuiWin, pane: MuxPane, line: String) {
    async fn do_event(
        lua: Option<Rc<mlua::Lua>>,
        name: String,
        window: GuiWin,
        pane: MuxPane,
        line: String,
    ) -> anyhow::Result<()> {
        if let Some(lua) = lua {
            let args = lua.pack_multi((window, pane, line))?;
            if let Err(err) = config::lua::emit_event(&lua, (name.clone(), args)).await {
                log::error!("while processing {} event: {:#}", name, err);
            }
        }
        Ok(())
    }

    promise::spawn::spawn(async move {
        config::with_lua_config_on_main_thread(move |lua| do_event(lua, name, window, pane, line))
            .await
    })
    .detach();
}

impl AskState {
    fn close(&mut self, pane_id: PaneId) {
        self.done = true;
        state::ask_closed(pane_id, self.opened);
        TermWindow::schedule_cancel_overlay_for_pane(self.window.clone(), pane_id);
    }

    fn apply(&mut self, pane_id: PaneId, outcome: Outcome) {
        match outcome {
            Outcome::Unchanged => {}
            Outcome::Changed => self.window.invalidate(),
            Outcome::Cancel => self.close(pane_id),
            Outcome::Submit(line) => {
                state::remember_question(&line);
                emit(
                    self.event.clone(),
                    self.gui_win.clone(),
                    MuxPane(pane_id),
                    line,
                );
                self.close(pane_id);
            }
        }
    }
}

impl AskOverlay {
    /// The row the ask line is drawn on: the cursor's, or the bottom row when
    /// a full-screen program has the pane.
    fn row(&self) -> StableRowIndex {
        let dims = self.delegate.get_dimensions();
        let bottom = dims.physical_top
            + (dims.viewport_rows as StableRowIndex)
                .saturating_sub(1)
                .max(0);
        if self.delegate.is_alt_screen_active() {
            return bottom;
        }
        let cursor = self.delegate.get_cursor_position();
        cursor.y.max(dims.physical_top).min(bottom)
    }

    /// The ask line as a row of the pane, and the column of its cursor.
    fn line(&self, cols: usize) -> (Line, usize) {
        let ask = self.state.lock();
        let view = editor::view(
            &ask.prefix,
            ask.editor.chars(),
            ask.editor.cursor(),
            cols,
            &char_width,
        );
        let mut prefix = CellAttributes::default();
        prefix.set_intensity(Intensity::Bold);
        if let Some(color) = state::options().colors.prefix {
            prefix.set_foreground(color);
        }
        let mut line = Line::with_width(cols, SEQ_ZERO);
        line.overlay_text_with_attribute(0, &view.lead, prefix, SEQ_ZERO);
        let lead_cols: usize = view.lead.chars().map(char_width).sum();
        line.overlay_text_with_attribute(
            lead_cols,
            &view.text,
            CellAttributes::default(),
            SEQ_ZERO,
        );
        (line, view.cursor_col)
    }
}

impl Pane for AskOverlay {
    fn pane_id(&self) -> PaneId {
        self.delegate.pane_id()
    }

    fn get_title(&self) -> String {
        self.delegate.get_title()
    }

    fn send_paste(&self, text: &str) -> anyhow::Result<()> {
        let mut ask = self.state.lock();
        if !ask.done {
            let outcome = ask.editor.insert_text(text);
            ask.apply(self.delegate.pane_id(), outcome);
        }
        Ok(())
    }

    fn send_composed_text(&self, text: &str) -> anyhow::Result<()> {
        self.send_paste(text)
    }

    fn reader(&self) -> anyhow::Result<Option<Box<dyn std::io::Read + Send>>> {
        Ok(None)
    }

    fn writer(&self) -> MappedMutexGuard<'_, dyn std::io::Write> {
        MutexGuard::map(self.sink.lock(), |sink| {
            let w: &mut dyn std::io::Write = sink;
            w
        })
    }

    fn resize(&self, size: TerminalSize) -> anyhow::Result<()> {
        self.delegate.resize(size)
    }

    fn key_up(&self, _key: KeyCode, _mods: KeyModifiers) -> anyhow::Result<()> {
        Ok(())
    }

    fn key_down(&self, key: KeyCode, mods: KeyModifiers) -> anyhow::Result<()> {
        let key = match map_key(key, mods.remove_positional_mods()) {
            Some(key) => key,
            None => return Ok(()),
        };
        let mut ask = self.state.lock();
        if !ask.done {
            let outcome = ask.editor.key(key);
            ask.apply(self.delegate.pane_id(), outcome);
        }
        Ok(())
    }

    fn mouse_event(&self, _event: MouseEvent) -> anyhow::Result<()> {
        Ok(())
    }

    fn perform_actions(&self, actions: Vec<termwiz::escape::Action>) {
        self.delegate.perform_actions(actions)
    }

    fn is_dead(&self) -> bool {
        self.delegate.is_dead()
    }

    fn palette(&self) -> ColorPalette {
        self.delegate.palette()
    }

    fn domain_id(&self) -> DomainId {
        self.delegate.domain_id()
    }

    fn erase_scrollback(&self, erase_mode: ScrollbackEraseMode) {
        self.delegate.erase_scrollback(erase_mode)
    }

    fn is_mouse_grabbed(&self) -> bool {
        false
    }

    fn is_alt_screen_active(&self) -> bool {
        false
    }

    fn set_clipboard(&self, clipboard: &Arc<dyn Clipboard>) {
        self.delegate.set_clipboard(clipboard)
    }

    fn get_current_working_dir(&self, policy: CachePolicy) -> Option<Url> {
        self.delegate.get_current_working_dir(policy)
    }

    fn get_cursor_position(&self) -> StableCursorPosition {
        let cols = self.delegate.get_dimensions().cols;
        let (_, x) = self.line(cols);
        StableCursorPosition {
            x,
            y: self.row(),
            shape: CursorShape::Default,
            visibility: CursorVisibility::Visible,
        }
    }

    fn get_current_seqno(&self) -> SequenceNo {
        self.delegate.get_current_seqno()
    }

    fn get_changed_since(
        &self,
        lines: Range<StableRowIndex>,
        seqno: SequenceNo,
    ) -> RangeSet<StableRowIndex> {
        let mut dirty = self.delegate.get_changed_since(lines.clone(), seqno);
        dirty.add(self.row());
        dirty.intersection_with_range(lines)
    }

    fn for_each_logical_line_in_stable_range_mut(
        &self,
        lines: Range<StableRowIndex>,
        for_line: &mut dyn ForEachPaneLogicalLine,
    ) {
        self.delegate
            .for_each_logical_line_in_stable_range_mut(lines, for_line);
    }

    fn get_logical_lines(&self, lines: Range<StableRowIndex>) -> Vec<LogicalLine> {
        self.delegate.get_logical_lines(lines)
    }

    fn with_lines_mut(&self, lines: Range<StableRowIndex>, with_lines: &mut dyn WithPaneLines) {
        // Everything of ours is worked out before the pane's own lines are
        // borrowed, as the terminal's other overlays do.
        let cols = self.delegate.get_dimensions().cols;
        let row = self.row();
        let (line, _) = self.line(cols);

        struct OverlayLines<'a> {
            with_lines: &'a mut dyn WithPaneLines,
            row: StableRowIndex,
            line: Line,
        }

        impl<'a> WithPaneLines for OverlayLines<'a> {
            fn with_lines_mut(&mut self, first_row: StableRowIndex, lines: &mut [&mut Line]) {
                let offset = self.row - first_row;
                if offset < 0 || offset as usize >= lines.len() {
                    self.with_lines.with_lines_mut(first_row, lines);
                    return;
                }
                // The pane's own lines, with the one row replaced by ours.
                let idx = offset as usize;
                let (before, rest) = lines.split_at_mut(idx);
                let (_, after) = rest.split_at_mut(1);
                let mut refs: Vec<&mut Line> = Vec::with_capacity(before.len() + 1 + after.len());
                for line in before.iter_mut() {
                    refs.push(&mut **line);
                }
                refs.push(&mut self.line);
                for line in after.iter_mut() {
                    refs.push(&mut **line);
                }
                self.with_lines.with_lines_mut(first_row, &mut refs);
            }
        }

        self.delegate.with_lines_mut(
            lines,
            &mut OverlayLines {
                with_lines,
                row,
                line,
            },
        );
    }

    fn get_lines(&self, lines: Range<StableRowIndex>) -> (StableRowIndex, Vec<Line>) {
        let cols = self.delegate.get_dimensions().cols;
        let row = self.row();
        let (ours, _) = self.line(cols);
        let (top, mut lines) = self.delegate.get_lines(lines);
        let offset = row - top;
        if offset >= 0 && (offset as usize) < lines.len() {
            lines[offset as usize] = ours;
        }
        (top, lines)
    }

    fn get_dimensions(&self) -> RenderableDimensions {
        self.delegate.get_dimensions()
    }
}
