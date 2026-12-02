//! LLeMbas TERM: remembering a command that ran, for the suggestions.
//!
//! The shell integration says that a command ended (the pane's status record,
//! which the layer reads). The command's text is then read from the pane's
//! own screen: the input line the shell marked. Nothing typed is followed,
//! so nothing typed while a program asked for a password can be taken: such
//! text is never on the screen.

use super::state;
use llembas_line::history::Entry;
use mux::pane::{Pane, PaneId};
use mux::Mux;
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use termwiz::cell::SemanticType;
use wezterm_term::{SemanticZone, StableRowIndex};

/// An input line of more rows than this is no command to remember.
const MAX_ROWS: StableRowIndex = 8;

/// The columns of a zone on one of its rows.
fn cols_for_row(zone: &SemanticZone, row: StableRowIndex) -> std::ops::Range<usize> {
    if row < zone.start_y || row > zone.end_y {
        0..0
    } else if zone.start_y == zone.end_y {
        zone.start_x.min(zone.end_x)..zone.start_x.max(zone.end_x).saturating_add(1)
    } else if row == zone.end_y {
        0..zone.end_x.saturating_add(1)
    } else if row == zone.start_y {
        zone.start_x..usize::MAX
    } else {
        0..usize::MAX
    }
}

/// The text of a zone: its rows joined, with a line break where a row ended
/// and was not carried on by wrapping.
pub(super) fn zone_text(pane: &Arc<dyn Pane>, zone: &SemanticZone) -> String {
    let (top, lines) = pane.get_lines(zone.start_y..zone.end_y + 1);
    let mut text = String::new();
    let mut wrapped = true;
    for (i, line) in lines.iter().enumerate() {
        let row = top + i as StableRowIndex;
        let cols = cols_for_row(zone, row);
        if cols.start >= cols.end {
            continue;
        }
        if !wrapped && !text.is_empty() {
            text.push('\n');
        }
        text.push_str(&line.columns_as_str(cols));
        wrapped = line.last_cell_was_wrapped();
    }
    text.trim_end().to_string()
}

fn remember(pane_id: PaneId, exit: i32, cwd: String) {
    if !state::options().history || state::is_private(pane_id) {
        return;
    }
    let pane = match Mux::try_get().and_then(|mux| mux.get_pane(pane_id)) {
        Some(pane) => pane,
        None => return,
    };
    if pane.is_alt_screen_active() {
        return;
    }
    let zones = match pane.get_semantic_zones() {
        Ok(zones) => zones,
        Err(_) => return,
    };
    // The command that ended is the last input line that something follows:
    // its output, or the next prompt. (An input line that nothing follows is
    // one still being typed.)
    let mut found = None;
    for (i, zone) in zones.iter().enumerate().rev() {
        if zone.semantic_type == SemanticType::Input && i + 1 < zones.len() {
            found = Some(*zone);
            break;
        }
    }
    let zone = match found {
        Some(zone) => zone,
        None => return,
    };
    if zone.end_y - zone.start_y >= MAX_ROWS
        || !state::first_time(pane_id, zone.start_y, zone.start_x)
    {
        return;
    }
    let command = zone_text(&pane, &zone);
    let time = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    state::history_add(Entry {
        command,
        exit,
        cwd,
        time,
    });
}

/// A command ended in this pane. Its text is read a moment later, when the
/// shell has drawn its next prompt, so that the line is seen to be complete.
pub fn command_ended(pane_id: PaneId, exit: i32, cwd: String) {
    promise::spawn::spawn(async move {
        smol::Timer::after(Duration::from_millis(150)).await;
        remember(pane_id, exit, cwd);
    })
    .detach();
}
