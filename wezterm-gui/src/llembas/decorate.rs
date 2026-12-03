//! LLeMbas TERM: what the terminal draws on the shell's input line.
//!
//! - the rest of the line, dimmed after the cursor: from the terminal's own
//!   history of commands, or from LLeMbas when the AI's autocomplete is on;
//! - the command line in colours;
//! - a word from the terminal at the cursor's row, for a moment.
//!
//! All of it is drawn at the moment a pane is painted and nowhere else:
//! nothing is written to the pane, and the terminal's own model of the screen
//! is not touched. The pane's lines are handed to the painter as they are,
//! except for the few rows that are drawn differently, which are copies. The
//! same way the terminal's quick select marks its matches.
//!
//! It needs the shell integration (which marks the cells of the input line)
//! and is off for a pane while a full-screen program has it.
//!
//! What a line of text means is `llembas_line` (the input line among the
//! cells, the parts of a command line, the history); this file fetches the
//! cells and places the result.

use super::{complete, state};
use llembas_line::complete::{decide, dir_of_url_path, same_host, Conditions};
use llembas_line::suggest;
use llembas_line::tokens::{self, Kind, Role};
use llembas_line::zone::{self, Zone};
use mux::pane::{CachePolicy, Pane, PaneId, WithPaneLines};
use mux::renderable::{RenderableDimensions, StableCursorPosition};
use mux::Mux;
use parking_lot::Mutex;
use std::collections::{HashMap, HashSet};
use std::io::Write;
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};
use termwiz::cell::{CellAttributes, Intensity, SemanticType};
use termwiz::color::ColorAttribute;
use termwiz::surface::{SequenceNo, SEQ_ZERO};
use wezterm_term::{Line, StableRowIndex};

/// An input line of more rows than this is left alone.
const MAX_ROWS: usize = 3;
/// How long it is remembered whether a command exists.
const COMMAND_MEMORY: Duration = Duration::from_secs(20);
/// How long what a directory of `PATH` holds, and which file systems are
/// mounted where, is taken as it was read.
const LISTING_MEMORY: Duration = Duration::from_secs(60);
/// The most names kept of one directory of `PATH`.
const LISTING_MAX: usize = 20_000;

/// What is drawn differently on one row.
#[derive(Debug, Clone)]
struct RowPlan {
    row: StableRowIndex,
    /// The text colour of some cells: first column, columns, colour.
    colors: Vec<(usize, usize, ColorAttribute)>,
    /// Text placed from a column on.
    texts: Vec<(usize, String, CellAttributes)>,
}

/// What is drawn differently in a pane.
#[derive(Debug, Clone, Default)]
pub struct Plan {
    /// By row, each row once.
    rows: Vec<RowPlan>,
    /// The rest of the line that is offered after the cursor, all of it.
    pub suggestion: Option<String>,
}

impl Plan {
    fn row_mut(&mut self, row: StableRowIndex) -> &mut RowPlan {
        let at = match self.rows.iter().position(|r| r.row == row) {
            Some(at) => at,
            None => {
                self.rows.push(RowPlan {
                    row,
                    colors: Vec::new(),
                    texts: Vec::new(),
                });
                self.rows.len() - 1
            }
        };
        &mut self.rows[at]
    }
}

/// What a plan was worked out for. While it is the same, so is the plan.
#[derive(Debug, Clone, PartialEq)]
struct PlanKey {
    seqno: SequenceNo,
    x: usize,
    y: StableRowIndex,
    cols: usize,
    top: StableRowIndex,
    active: bool,
    generation: u64,
}

lazy_static::lazy_static! {
    static ref PLANS: Mutex<HashMap<PaneId, (PlanKey, Option<Arc<Plan>>)>> =
        Mutex::new(HashMap::new());
    /// Whether a command exists, and when that was looked up.
    static ref COMMANDS: Mutex<HashMap<String, (bool, Instant)>> = Mutex::new(HashMap::new());
    /// The names in each directory of `PATH`, and when they were read; `None`
    /// for a directory that is not looked into (another machine's files).
    static ref LISTINGS: Mutex<HashMap<PathBuf, (Option<HashSet<String>>, Instant)>> =
        Mutex::new(HashMap::new());
    /// The mount points whose files are another machine's (or behind an
    /// automounter), and when they were read.
    static ref REMOTE_MOUNTS: Mutex<Option<(Vec<PathBuf>, Instant)>> = Mutex::new(None);
}

/// File systems whose files may be on another machine, or only reached by
/// mounting them: a `stat` there can take long or hang, and it would be done
/// while the window is painted. Such paths are never looked at.
fn is_remote_fs(fstype: &str) -> bool {
    matches!(
        fstype,
        "nfs"
            | "nfs4"
            | "cifs"
            | "smb3"
            | "smbfs"
            | "9p"
            | "drvfs"
            | "afs"
            | "ceph"
            | "glusterfs"
            | "lustre"
            | "davfs"
            | "autofs"
            | "fuse"
            | "fuseblk"
    ) || fstype.starts_with("fuse.")
}

/// Is this path on such a file system (or under one)? By `/proc/self/mounts`,
/// read at most once a minute; where it cannot be read, nothing is.
fn on_remote_fs(path: &Path) -> bool {
    let mut cached = REMOTE_MOUNTS.lock();
    let fresh = matches!(&*cached, Some((_, at)) if at.elapsed() < LISTING_MEMORY);
    if !fresh {
        let mut remote = Vec::new();
        if let Ok(mounts) = std::fs::read_to_string("/proc/self/mounts") {
            for line in mounts.lines().take(4096) {
                let mut fields = line.split(' ');
                let (point, fstype) = match (fields.nth(1), fields.next()) {
                    (Some(point), Some(fstype)) => (point, fstype),
                    _ => continue,
                };
                if is_remote_fs(fstype) {
                    // the kernel writes a space in a mount point as \040
                    remote.push(PathBuf::from(point.replace("\\040", " ")));
                }
            }
        }
        *cached = Some((remote, Instant::now()));
    }
    match &*cached {
        Some((remote, _)) => remote.iter().any(|point| path.starts_with(point)),
        None => false,
    }
}

/// Is `word` a name in this directory of `PATH`? From a listing of the
/// directory read at most once a minute, never a `stat` per word typed.
fn listed(dir: &Path, word: &str) -> bool {
    let mut listings = LISTINGS.lock();
    let stale = match listings.get(dir) {
        Some((_, at)) => at.elapsed() >= LISTING_MEMORY,
        None => true,
    };
    if stale {
        let names = if !dir.is_absolute() || on_remote_fs(dir) {
            None
        } else {
            let mut names = HashSet::new();
            if let Ok(entries) = std::fs::read_dir(dir) {
                for entry in entries.flatten().take(LISTING_MAX) {
                    if let Some(name) = entry.file_name().to_str() {
                        names.insert(name.to_string());
                    }
                }
            }
            Some(names)
        };
        if listings.len() > 256 {
            listings.clear();
        }
        listings.insert(dir.to_path_buf(), (names, Instant::now()));
    }
    match listings.get(dir) {
        Some((Some(names), _)) => names.contains(word),
        _ => false,
    }
}

/// The columns a character takes.
fn char_width(c: char) -> usize {
    let mut buf = [0u8; 4];
    wezterm_term::unicode_column_width(c.encode_utf8(&mut buf), None)
}

fn text_width(text: &str) -> usize {
    text.chars().map(char_width).sum()
}

/// The cells of a line, for `llembas_line::zone`.
fn row_of(line: &Line) -> zone::Row {
    line.visible_cells()
        .map(|cell| zone::Cell {
            col: cell.cell_index(),
            width: cell.width(),
            text: cell.str().to_string(),
            input: cell.attrs().semantic_type() == SemanticType::Input,
        })
        .collect()
}

/// The column after the last cell of a line that shows something.
fn used_cols(line: &Line) -> usize {
    let mut used = 0;
    for cell in line.visible_cells() {
        if !cell.str().trim().is_empty() {
            used = cell.cell_index() + cell.width().max(1);
        }
    }
    used
}

/// The blank columns of a line from column `from` on, up to the first cell
/// that shows something.
fn blank_room(line: &Line, from: usize, cols: usize) -> usize {
    if from >= cols {
        return 0;
    }
    let mut end = cols;
    for cell in line.visible_cells() {
        if cell.cell_index() >= from && !cell.str().trim().is_empty() {
            end = cell.cell_index().min(cols);
            break;
        }
    }
    end.saturating_sub(from)
}

#[cfg(unix)]
fn this_host() -> Option<String> {
    let mut buf = [0u8; 256];
    let rc = unsafe { libc::gethostname(buf.as_mut_ptr() as *mut libc::c_char, buf.len() - 1) };
    if rc != 0 {
        return None;
    }
    let len = buf.iter().position(|b| *b == 0).unwrap_or(buf.len());
    Some(String::from_utf8_lossy(&buf[..len]).to_lowercase())
}

#[cfg(not(unix))]
fn this_host() -> Option<String> {
    None
}

/// Is `host` (of a pane's directory, as its shell reported it) this machine?
fn is_this_host(host: &str) -> bool {
    if host.is_empty() || host == "localhost" {
        return true;
    }
    same_host(host, this_host().as_deref())
}

/// What can be looked up for a pane whose shell is on this machine: whether a
/// command exists and whether a path does. `None` for a shell somewhere else
/// (a pane of another domain, or `ssh` inside a pane), where this machine's
/// files say nothing.
struct Lookups {
    cwd: Option<PathBuf>,
}

impl Lookups {
    fn for_pane(pane: &Arc<dyn Pane>) -> Option<Lookups> {
        let mux = Mux::try_get()?;
        let domain = mux.get_domain(pane.domain_id())?;
        if domain.domain_name() != "local" {
            return None;
        }
        let cwd = match pane.get_current_working_dir(CachePolicy::AllowStale) {
            Some(url) => {
                if !is_this_host(url.host_str().unwrap_or("")) {
                    return None;
                }
                // The shell integration reports `file://<host><directory>`,
                // and the URL's own "to a file path" refuses every URL that
                // names a host: so the path is decoded for what it is.
                dir_of_url_path(url.path()).map(PathBuf::from)
            }
            None => None,
        };
        Some(Lookups { cwd })
    }

    /// The directory a program started for this pane is given: the pane's
    /// own, else the person's home.
    fn dir(&self) -> String {
        self.cwd
            .as_ref()
            .and_then(|cwd| cwd.to_str())
            .filter(|cwd| cwd.starts_with('/'))
            .map(|cwd| cwd.to_string())
            .unwrap_or_else(|| config::HOME_DIR.to_string_lossy().into_owned())
    }

    /// A word as a path of this machine; `None` when it cannot be one.
    fn resolve(&self, word: &str) -> Option<PathBuf> {
        if word.is_empty() || word.len() > 512 {
            return None;
        }
        if word == "~" {
            return Some(config::HOME_DIR.clone());
        }
        if let Some(rest) = word.strip_prefix("~/") {
            return Some(config::HOME_DIR.join(rest));
        }
        if word.starts_with('~') {
            return None;
        }
        let path = Path::new(word);
        if path.is_absolute() {
            return Some(path.to_path_buf());
        }
        self.cwd.as_ref().map(|cwd| cwd.join(path))
    }

    fn path_exists(&self, word: &str) -> bool {
        match self.resolve(word) {
            // never a path whose files may be another machine's: a `stat`
            // there can hang the window
            Some(path) => !on_remote_fs(&path) && path.exists(),
            None => false,
        }
    }

    fn command_exists(&self, word: &str) -> bool {
        if word.is_empty() {
            return false;
        }
        if tokens::is_builtin(word) {
            return true;
        }
        if word.contains('/') {
            return match self.resolve(word) {
                Some(path) => !on_remote_fs(&path) && is_program(&path),
                None => false,
            };
        }
        let now = Instant::now();
        let mut known = COMMANDS.lock();
        if let Some((exists, at)) = known.get(word) {
            if now.duration_since(*at) < COMMAND_MEMORY {
                return *exists;
            }
        }
        // a name in a directory's listing, and only then one look at that
        // file (is it a program)
        let exists = match std::env::var_os("PATH") {
            Some(path) => std::env::split_paths(&path)
                .any(|dir| listed(&dir, word) && is_program(&dir.join(word))),
            None => false,
        };
        if known.len() > 1024 {
            known.clear();
        }
        known.insert(word.to_string(), (exists, now));
        exists
    }
}

#[cfg(unix)]
fn is_program(path: &Path) -> bool {
    use std::os::unix::fs::PermissionsExt;
    match std::fs::metadata(path) {
        Ok(meta) => meta.is_file() && meta.permissions().mode() & 0o111 != 0,
        Err(_) => false,
    }
}

#[cfg(not(unix))]
fn is_program(path: &Path) -> bool {
    path.is_file()
}

/// THE answer to "is this pane's shell on this machine, and in which
/// directory" (the layer asks it through `wezterm.llembas.local_dir`): the
/// directory when the pane is of the local domain and its shell reported a
/// directory of this machine; `None` otherwise.
pub fn local_dir(pane: &Arc<dyn Pane>) -> Option<String> {
    let lookups = Lookups::for_pane(pane)?;
    let cwd = lookups.cwd?;
    let cwd = cwd.to_str()?;
    if cwd.starts_with('/') {
        Some(cwd.to_string())
    } else {
        None
    }
}

/// The colours of the input line.
fn highlight(
    pane: &Arc<dyn Pane>,
    colors: &state::Colors,
    zone: &Zone,
    top: StableRowIndex,
    plan: &mut Plan,
) {
    let parsed = tokens::parse(&zone.text);
    if parsed.tokens.is_empty() {
        return;
    }
    let mut token_colors: Vec<state::Color> = parsed
        .tokens
        .iter()
        .map(|token| match token.kind {
            Kind::Option => colors.option,
            Kind::String => colors.string,
            Kind::Variable => colors.variable,
            Kind::Operator => colors.operator,
            Kind::Comment => colors.comment,
            // decided below, by what the word turns out to be
            Kind::Command | Kind::Word => None,
        })
        .collect();

    // Whether a command exists, whether a path does: only where this
    // machine's files can say.
    if let Some(lookups) = Lookups::for_pane(pane) {
        for word in &parsed.words {
            let value = match &word.value {
                Some(value) => value,
                None => continue,
            };
            let (kind, color) = match word.role {
                Role::Command => (
                    Kind::Command,
                    if lookups.command_exists(value) {
                        colors.command
                    } else {
                        colors.unknown
                    },
                ),
                Role::Argument | Role::Target => {
                    if !lookups.path_exists(value) {
                        continue;
                    }
                    (Kind::Word, colors.path)
                }
                Role::Option | Role::Assignment => continue,
            };
            for (i, token) in parsed.tokens.iter().enumerate() {
                if token.kind == kind && token.start >= word.start && token.end <= word.end {
                    token_colors[i] = color;
                }
            }
        }
    }

    let mut t = 0;
    for piece in &zone.pieces {
        while t < parsed.tokens.len() && parsed.tokens[t].end <= piece.start {
            t += 1;
        }
        if t >= parsed.tokens.len() {
            break;
        }
        let token = &parsed.tokens[t];
        if piece.start < token.start {
            continue;
        }
        if let Some(color) = token_colors[t] {
            plan.row_mut(top + piece.row as StableRowIndex)
                .colors
                .push((piece.col, piece.width, color));
        }
    }
}

/// The rest of the line, offered after the cursor.
fn ghost(
    pane: &Arc<dyn Pane>,
    options: &state::Options,
    zone: &Zone,
    line: &Line,
    cursor: &StableCursorPosition,
    cols: usize,
    plan: &mut Plan,
) {
    let at_end = zone.at_end();
    let typed = zone.typed();
    let pane_id = pane.pane_id();
    let mut found: Option<(String, suggest::Source)> = None;
    if at_end && options.suggestions && !typed.trim().is_empty() {
        if let Some(rest) = state::history_suggest(typed) {
            found = Some((rest, suggest::Source::History));
        }
    }
    // LLeMbas is asked only when the history has nothing, never for a private
    // pane, and only for a shell on this machine: `decide` is the one place
    // that says so, and why not when not.
    if options.ai_complete {
        let lookups = Lookups::for_pane(pane);
        let shell = complete::shell_of(pane);
        let conditions = Conditions {
            on: options.ai_complete,
            engine: !options.cli.is_empty(),
            private: state::is_private(pane_id),
            this_machine: lookups.is_some(),
            at_end,
            history: found.is_some(),
            // the caller draws nothing here unless the shell is at its prompt
            at_prompt: true,
            shell: shell.is_some(),
        };
        match (decide(&conditions, typed), lookups, shell) {
            (Ok(line), Some(lookups), Some(shell)) => {
                if let Some(rest) = complete::suggestion(pane, line, options, lookups.dir(), shell)
                {
                    found = Some((rest, suggest::Source::Ai));
                }
            }
            (Err(why), _, _) => complete::skipped(why),
            _ => {}
        }
    }
    if !at_end {
        return;
    }
    let (rest, source) = match found {
        Some(found) => found,
        None => return,
    };
    let rest = match suggest::clean_rest(&rest) {
        Some(rest) => rest,
        None => return,
    };
    let shown = suggest::fit(&rest, blank_room(line, cursor.x, cols), &char_width);
    if shown.is_empty() {
        return;
    }
    // what a key takes is what is drawn: a cut suggestion gives its drawn part
    let taken = suggest::drawn_part(&rest, &shown);
    let mut attr = CellAttributes::default();
    match options.colors.ghost {
        Some(color) => {
            attr.set_foreground(color);
        }
        None => {
            attr.set_intensity(Intensity::Half);
        }
    }
    // what LLeMbas offered is told apart from what the history did
    if source == suggest::Source::Ai {
        attr.set_italic(true);
    }
    plan.row_mut(cursor.y).texts.push((cursor.x, shown, attr));
    if !taken.is_empty() {
        plan.suggestion = Some(taken);
    }
}

/// A standing word that must cover nothing (a command waits at the prompt):
/// dimmed, at the right of the cursor's row when all of it fits beside what
/// the row shows; else on the row below when that row is empty; else cut,
/// beside what the row shows; else not at all.
fn place_gentle(
    text: &str,
    line: &Line,
    below: Option<&Line>,
    row: StableRowIndex,
    taken: usize,
    cols: usize,
    colors: &state::Colors,
    plan: &mut Plan,
) {
    let mut attr = CellAttributes::default();
    match colors.ghost {
        Some(color) => {
            attr.set_foreground(color);
        }
        None => {
            attr.set_intensity(Intensity::Half);
        }
    }
    let wanted = text_width(text);
    let free = cols.saturating_sub(used_cols(line).max(taken) + 2);
    let (row, shown) = if free >= wanted {
        (row, text.to_string())
    } else if below.map(used_cols) == Some(0) && cols > 2 {
        (row + 1, suggest::fit(text, cols - 1, &char_width))
    } else if free >= 12 {
        (row, suggest::fit(text, free, &char_width))
    } else {
        return;
    };
    if shown.is_empty() {
        return;
    }
    let col = cols.saturating_sub(text_width(&shown));
    plan.row_mut(row).texts.push((col, shown, attr));
}

/// A word from the terminal, at the right of a row.
fn place_notice(
    text: &str,
    line: Option<&Line>,
    row: StableRowIndex,
    taken: usize,
    cols: usize,
    colors: &state::Colors,
    plan: &mut Plan,
) {
    let mut attr = CellAttributes::default();
    attr.set_italic(true);
    if let Some(color) = colors.notice {
        attr.set_foreground(color);
    }
    let used = line.map(used_cols).unwrap_or(0).max(taken);
    let free = cols.saturating_sub(used + 2);
    let wanted = text_width(text);
    let room = if free >= wanted.min(16) {
        free
    } else {
        // no room beside what the row shows: over its end, set apart
        attr.set_reverse(true);
        cols.saturating_sub(1)
    };
    let shown = suggest::fit(text, room, &char_width);
    if shown.is_empty() {
        return;
    }
    let col = cols.saturating_sub(text_width(&shown));
    plan.row_mut(row).texts.push((col, shown, attr));
}

/// Does an input line that shows something stand above the cursor's row, on
/// the rows that row carries on from? Asked when the cursor's own row holds
/// no input: a line carried on over rows, or none at all. Only the few rows
/// already fetched are looked at, never the whole scrollback.
fn input_stands(lines: &[Line], rows: &[zone::Row], at: usize) -> bool {
    let mut i = at;
    let mut steps = 0;
    while i > 0 && steps < MAX_ROWS && lines[i - 1].last_cell_was_wrapped() {
        i -= 1;
        steps += 1;
        if zone::row_has_input(&rows[i]) {
            return true;
        }
    }
    false
}

fn compute(
    pane: &Arc<dyn Pane>,
    active: bool,
    options: &state::Options,
    notice: Option<String>,
    hint: Option<state::Hint>,
    cursor: &StableCursorPosition,
    dims: &RenderableDimensions,
) -> Option<Plan> {
    let mut plan = Plan::default();
    let alt = pane.is_alt_screen_active();
    let bottom = dims.physical_top + (dims.viewport_rows as StableRowIndex - 1).max(0);
    let around = MAX_ROWS as StableRowIndex;

    let mut cursor_line: Option<Line> = None;
    let mut below_line: Option<Line> = None;
    let mut taken = 0;
    if !alt {
        let first = (cursor.y - around).max(dims.scrollback_top);
        let (top, lines) = pane.get_lines(first..cursor.y + around + 1);
        let at = cursor.y - top;
        if at >= 0 && (at as usize) < lines.len() {
            let at = at as usize;
            // The input mark: whether anything stands on the input line of
            // the prompt the pane's status record is of. LLeMbas places a
            // command only at an empty one.
            let marking = if options.input_mark {
                state::status_at_prompt(pane.pane_id())
            } else {
                None
            };
            let drawing = options.suggestions || options.highlight || options.ai_complete;
            let rows: Vec<zone::Row> = if drawing || marking.is_some() {
                lines.iter().map(row_of).collect()
            } else {
                Vec::new()
            };
            if let Some(status) = &marking {
                let typed = zone::row_has_input(&rows[at]) || input_stands(&lines, &rows, at);
                state::mark_input(pane.pane_id(), status, typed);
            }
            if drawing {
                if let Some(zone) = zone::input_zone(&rows, at, cursor.x, dims.cols, MAX_ROWS) {
                    if options.highlight {
                        highlight(pane, &options.colors, &zone, top, &mut plan);
                    }
                    // a suggestion only where the shell is at its prompt: what
                    // is typed while a command runs is that command's
                    if active
                        && (options.suggestions || options.ai_complete)
                        && state::shell_at_prompt(pane.pane_id())
                    {
                        ghost(
                            pane, options, &zone, &lines[at], cursor, dims.cols, &mut plan,
                        );
                    }
                }
            }
            if let Some(row) = plan.rows.iter().find(|r| r.row == cursor.y) {
                for (col, text, _) in &row.texts {
                    taken = taken.max(col + text_width(text));
                }
            }
            taken = taken.max(cursor.x + 1);
            cursor_line = Some(lines[at].clone());
            if cursor.y < bottom {
                below_line = lines.get(at + 1).cloned();
            }
        }
    }

    // A word in passing is shown first; the standing word is there again
    // when its moment is over. A gentle one never covers anything, so in a
    // full-screen program it is simply not drawn.
    let (notice, gentle) = match (notice, hint) {
        (Some(text), _) => (Some(text), None),
        (None, Some(hint)) if hint.gentle => (None, Some(hint.text)),
        (None, Some(hint)) => (Some(hint.text), None),
        (None, None) => (None, None),
    };
    if let (Some(text), Some(line)) = (&gentle, &cursor_line) {
        place_gentle(
            text,
            line,
            below_line.as_ref(),
            cursor.y,
            taken,
            dims.cols,
            &options.colors,
            &mut plan,
        );
    }

    if let Some(text) = notice {
        if alt || cursor_line.is_none() {
            let (top, lines) = pane.get_lines(bottom..bottom + 1);
            let line = if top == bottom { lines.first() } else { None };
            place_notice(
                &text,
                line,
                bottom,
                0,
                dims.cols,
                &options.colors,
                &mut plan,
            );
        } else {
            place_notice(
                &text,
                cursor_line.as_ref(),
                cursor.y,
                taken,
                dims.cols,
                &options.colors,
                &mut plan,
            );
        }
    }

    if plan.rows.is_empty() {
        return None;
    }
    plan.rows.sort_by_key(|r| r.row);
    Some(plan)
}

/// What is drawn differently in this pane now; `None` for nothing, which is
/// the answer for every pane until the layer turned something on.
pub fn plan_for(pane: &Arc<dyn Pane>, active: bool) -> Option<Arc<Plan>> {
    let pane_id = pane.pane_id();
    let options = state::options_for(pane_id);
    let notice = state::notice(pane_id);
    let hint = state::hint(pane_id);
    let marking = options.input_mark && state::status_at_prompt(pane_id).is_some();
    if !(options.suggestions || options.highlight || options.ai_complete)
        && notice.is_none()
        && hint.is_none()
        && !marking
    {
        return None;
    }
    // The pane itself, never something drawn over it (search, copy mode, the
    // ask line): those draw their own.
    let real = Mux::try_get()?.get_pane(pane_id)?;
    if Arc::as_ptr(&real) as *const () != Arc::as_ptr(pane) as *const () {
        return None;
    }

    let cursor = pane.get_cursor_position();
    let dims = pane.get_dimensions();
    let key = PlanKey {
        seqno: pane.get_current_seqno(),
        x: cursor.x,
        y: cursor.y,
        cols: dims.cols,
        top: dims.physical_top,
        active,
        generation: state::generation(),
    };
    if let Some((known, plan)) = PLANS.lock().get(&pane_id) {
        if *known == key {
            return plan.clone();
        }
    }
    let plan = compute(pane, active, &options, notice, hint, &cursor, &dims).map(Arc::new);
    let mut plans = PLANS.lock();
    if plans.len() > 256 {
        plans.clear();
    }
    plans.insert(pane_id, (key, plan.clone()));
    plan
}

/// Hand a pane's lines to the painter, with what the terminal draws on them.
/// Called where a pane is painted, in place of the pane's own `with_lines_mut`.
pub fn with_lines_mut(
    pane: &Arc<dyn Pane>,
    active: bool,
    lines: Range<StableRowIndex>,
    with_lines: &mut dyn WithPaneLines,
) {
    let plan = match plan_for(pane, active) {
        Some(plan) => plan,
        None => {
            pane.with_lines_mut(lines, with_lines);
            return;
        }
    };

    struct Decorated<'a> {
        with_lines: &'a mut dyn WithPaneLines,
        plan: Arc<Plan>,
    }

    impl<'a> WithPaneLines for Decorated<'a> {
        fn with_lines_mut(&mut self, first_row: StableRowIndex, lines: &mut [&mut Line]) {
            // Copies of the rows that are drawn differently; every other row
            // is handed on as it is.
            let mut changed: Vec<(usize, Line)> = Vec::new();
            for row in &self.plan.rows {
                let offset = row.row - first_row;
                if offset < 0 || offset as usize >= lines.len() {
                    continue;
                }
                let idx = offset as usize;
                let mut line: Line = (*lines[idx]).clone();
                if !row.colors.is_empty() {
                    let cells = line.cells_mut_for_attr_changes_only();
                    for (col, width, color) in &row.colors {
                        for c in *col..(*col + *width) {
                            if let Some(cell) = cells.get_mut(c) {
                                cell.attrs_mut().set_foreground(*color);
                            }
                        }
                    }
                }
                for (col, text, attr) in &row.texts {
                    line.overlay_text_with_attribute(*col, text, attr.clone(), SEQ_ZERO);
                }
                line.clear_appdata();
                changed.push((idx, line));
            }
            if changed.is_empty() {
                self.with_lines.with_lines_mut(first_row, lines);
                return;
            }
            let mut ours = changed
                .iter_mut()
                .map(|(idx, line)| (*idx, line))
                .peekable();
            let mut refs: Vec<&mut Line> = Vec::with_capacity(lines.len());
            for (idx, line) in lines.iter_mut().enumerate() {
                let replaced = match ours.peek() {
                    Some((at, _)) => *at == idx,
                    None => false,
                };
                if replaced {
                    if let Some((_, line)) = ours.next() {
                        refs.push(line);
                        continue;
                    }
                }
                refs.push(&mut **line);
            }
            self.with_lines.with_lines_mut(first_row, &mut refs);
        }
    }

    pane.with_lines_mut(lines, &mut Decorated { with_lines, plan });
}

/// A key that takes the suggestion shown after the cursor: Right or End takes
/// all of it, Alt+Right one word. What is taken is sent to the shell as if it
/// were typed; nothing runs. `false` when there is no suggestion, or the key
/// is another: then the key goes where it always went.
pub fn take_suggestion(
    pane: &Arc<dyn Pane>,
    key: &::window::KeyCode,
    mods: ::window::Modifiers,
) -> bool {
    use ::window::{KeyCode, Modifiers};
    let mods = mods.remove_positional_mods();
    let arrow = matches!(key, KeyCode::RightArrow);
    let whole = (arrow || matches!(key, KeyCode::End)) && mods == Modifiers::NONE;
    let word = arrow && mods == Modifiers::ALT;
    if !whole && !word {
        return false;
    }
    // A key went to the shell that its screen does not show yet: the line
    // drawn is not the line as it is, and the suggestion may not fit it.
    if state::key_unseen(pane.pane_id(), pane.get_current_seqno() as u64) {
        return false;
    }
    let plan = match plan_for(pane, true) {
        Some(plan) => plan,
        None => return false,
    };
    let rest = match &plan.suggestion {
        Some(rest) => rest,
        None => return false,
    };
    let text = if whole {
        rest.as_str()
    } else {
        suggest::first_word(rest)
    };
    if text.is_empty() {
        return false;
    }
    pane.writer().write_all(text.as_bytes()).is_ok()
}

/// A key went to the pane (it was not a suggestion taken): until the pane
/// shows output again, no suggestion is taken (`take_suggestion`).
pub fn key_sent(pane: &Arc<dyn Pane>) {
    state::key_sent(pane.pane_id(), pane.get_current_seqno() as u64);
}
