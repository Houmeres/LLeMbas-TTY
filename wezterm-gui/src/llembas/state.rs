//! LLeMbas TERM: what the layer said is on, and what outlives one pane.

use llembas_line::history::{self, Entry, History};
use mux::pane::PaneId;
use parking_lot::Mutex;
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};
use termwiz::color::ColorAttribute;
use wezterm_term::StableRowIndex;

/// How long a word from the terminal stays at the cursor's row.
pub const NOTICE_TIME: Duration = Duration::from_secs(4);

/// A colour of the layer's options: `None` leaves a cell as it was.
pub type Color = Option<ColorAttribute>;

/// The colours the terminal's own drawing uses. They come from the layer's
/// options (`colors`), where each is a number of the colour scheme's palette
/// by default, so that every one follows the theme.
#[derive(Debug, Clone, PartialEq)]
pub struct Colors {
    pub prefix: Color,
    pub ghost: Color,
    pub notice: Color,
    pub command: Color,
    pub unknown: Color,
    pub option: Color,
    pub string: Color,
    pub variable: Color,
    pub operator: Color,
    pub comment: Color,
    pub path: Color,
}

impl Default for Colors {
    fn default() -> Self {
        // the same as M.COLORS in llembas/lua/llembas/core.lua
        let palette = |n: u8| Some(ColorAttribute::PaletteIndex(n));
        Colors {
            prefix: palette(6),
            ghost: palette(8),
            notice: palette(3),
            command: palette(2),
            unknown: None,
            option: None,
            string: palette(3),
            variable: palette(6),
            operator: palette(5),
            comment: palette(8),
            path: palette(4),
        }
    }
}

/// What the layer said is on. Until it says anything, nothing is: a terminal
/// started without the layer draws nothing of ours.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Options {
    pub suggestions: bool,
    pub highlight: bool,
    pub ai_complete: bool,
    /// The path of the LLeMbas CLI; empty when there is none.
    pub cli: String,
    /// The autocomplete model chosen in the terminal; empty for the engine's own.
    pub ac_model: String,
    /// How long the engine is given for a completion; 0 for the default.
    pub ac_timeout_ms: u64,
    /// The engine knows `--debug`: it is asked to say its decisions.
    pub ac_debug: bool,
    /// Write the input mark of panes whose status record is known (AI is on).
    pub input_mark: bool,
    pub history: bool,
    pub history_max: usize,
    pub colors: Colors,
}

/// What is on in one pane: the settings of that pane's own directory, which
/// the layer says per pane (`configure_pane`). They win over [`Options`] for
/// that pane, so that two windows in two directories each keep their own.
#[derive(Debug, Clone, PartialEq)]
pub struct PaneSwitches {
    pub suggestions: bool,
    pub highlight: bool,
    pub ai_complete: bool,
    pub ac_model: String,
    pub input_mark: bool,
}

/// The terminal's own history of commands, once it was needed.
struct Commands {
    history: History,
    max: usize,
}

lazy_static::lazy_static! {
    static ref OPTIONS: Mutex<Options> = Mutex::new(Options::default());
    /// What is on in a pane, where the layer said it for that pane.
    static ref PANE_SWITCHES: Mutex<HashMap<PaneId, PaneSwitches>> = Mutex::new(HashMap::new());
    /// The output a pane had when a key was last sent to it (its seqno).
    static ref KEYS_SENT: Mutex<HashMap<PaneId, u64>> = Mutex::new(HashMap::new());
    /// Earlier questions of the ask line, for this run of the terminal only.
    static ref QUESTIONS: Mutex<Vec<String>> = Mutex::new(Vec::new());
    /// Panes the person marked private: nothing of them is remembered or sent.
    static ref PRIVATE: Mutex<HashSet<PaneId>> = Mutex::new(HashSet::new());
    /// A word for the person at the cursor's row of a pane, and until when.
    static ref NOTICES: Mutex<HashMap<PaneId, (String, Instant)>> = Mutex::new(HashMap::new());
    /// A word that stands at the cursor's row of a pane until it is taken away.
    static ref HINTS: Mutex<HashMap<PaneId, Hint>> = Mutex::new(HashMap::new());
    /// Where the shell of a pane stands, as its status record said.
    static ref STATUS: Mutex<HashMap<PaneId, PaneStatus>> = Mutex::new(HashMap::new());
    /// The input mark last written for a pane: the record's id and seq, typed.
    static ref MARKS: Mutex<HashMap<PaneId, (String, u64, bool)>> = Mutex::new(HashMap::new());
    /// Panes whose line is the ask line now, and which opening of it.
    static ref ASKING: Mutex<HashMap<PaneId, u64>> = Mutex::new(HashMap::new());
    static ref COMMANDS: Mutex<Option<Commands>> = Mutex::new(None);
    /// Where the command last remembered for a pane stood on its screen.
    static ref REMEMBERED: Mutex<HashMap<PaneId, (StableRowIndex, usize)>> =
        Mutex::new(HashMap::new());
}

/// Goes up whenever something changed that what is drawn depends on and the
/// pane's own content does not show: an option, a notice, the history, an
/// answer that arrived.
static GENERATION: AtomicU64 = AtomicU64::new(0);

pub fn generation() -> u64 {
    GENERATION.load(Ordering::Relaxed)
}

pub fn changed() {
    GENERATION.fetch_add(1, Ordering::Relaxed);
}

pub fn options() -> Options {
    OPTIONS.lock().clone()
}

pub fn set_options(options: Options) {
    *OPTIONS.lock() = options;
    changed();
}

/// What is on in this pane: the options, with what the layer said for the
/// pane in their place.
pub fn options_for(pane_id: PaneId) -> Options {
    let mut options = options();
    if let Some(switches) = PANE_SWITCHES.lock().get(&pane_id) {
        options.suggestions = switches.suggestions;
        options.highlight = switches.highlight;
        options.ai_complete = switches.ai_complete;
        options.ac_model = switches.ac_model.clone();
        options.input_mark = switches.input_mark;
    }
    options
}

/// The layer says what is on in one pane. Returns what was said before,
/// when it differs (`None` when nothing changed).
pub fn set_pane_switches(pane_id: PaneId, switches: PaneSwitches) -> Option<Option<PaneSwitches>> {
    let mut all = PANE_SWITCHES.lock();
    let old = all.get(&pane_id).cloned();
    if old.as_ref() == Some(&switches) {
        return None;
    }
    if all.len() > 512 {
        all.clear();
    }
    all.insert(pane_id, switches);
    drop(all);
    changed();
    Some(old)
}

/// A key went to the pane (it may not be on its screen yet).
pub fn key_sent(pane_id: PaneId, seqno: u64) {
    let mut sent = KEYS_SENT.lock();
    if sent.len() > 512 {
        sent.clear();
    }
    sent.insert(pane_id, seqno);
}

/// Was a key sent to the pane that its screen may not show yet: the pane has
/// had no output since? Then what is drawn may not be the line as it is.
pub fn key_unseen(pane_id: PaneId, seqno: u64) -> bool {
    KEYS_SENT.lock().get(&pane_id) == Some(&seqno)
}

/// The ask line of a pane was opened. Returns which opening it is, for
/// `ask_closed`: an ask line that goes away late must not take the mark of
/// the one that was opened after it.
pub fn ask_opened(pane_id: PaneId) -> u64 {
    static NEXT: AtomicU64 = AtomicU64::new(1);
    let opened = NEXT.fetch_add(1, Ordering::Relaxed);
    ASKING.lock().insert(pane_id, opened);
    opened
}

pub fn ask_closed(pane_id: PaneId, opened: u64) {
    let mut asking = ASKING.lock();
    if asking.get(&pane_id) == Some(&opened) {
        asking.remove(&pane_id);
    }
}

/// Is the line of this pane the ask line now?
pub fn asking(pane_id: PaneId) -> bool {
    ASKING.lock().contains_key(&pane_id)
}

pub fn questions() -> Vec<String> {
    QUESTIONS.lock().clone()
}

pub fn remember_question(line: &str) {
    llembas_line::editor::remember(&mut QUESTIONS.lock(), line);
}

pub fn set_private(pane_id: PaneId, on: bool) {
    let mut private = PRIVATE.lock();
    if on {
        private.insert(pane_id);
    } else {
        private.remove(&pane_id);
    }
    drop(private);
    changed();
}

pub fn is_private(pane_id: PaneId) -> bool {
    PRIVATE.lock().contains(&pane_id)
}

pub fn set_notice(pane_id: PaneId, text: String) {
    NOTICES
        .lock()
        .insert(pane_id, (text, Instant::now() + NOTICE_TIME));
    changed();
}

/// The word for a pane, while its time lasts.
pub fn notice(pane_id: PaneId) -> Option<String> {
    let mut notices = NOTICES.lock();
    let live = match notices.get(&pane_id) {
        Some((text, until)) if Instant::now() < *until => Some(text.clone()),
        Some(_) => None,
        None => return None,
    };
    if live.is_none() {
        notices.remove(&pane_id);
    }
    live
}

/// Where the shell of a pane stands: its status record's id and seq, whether
/// it is at a prompt, and the directory the records are kept in - only when
/// the input mark is to be written (AI is on, and the record is the one the
/// pane's own shell keeps).
#[derive(Debug, Clone, PartialEq)]
pub struct PaneStatus {
    pub id: String,
    pub seq: u64,
    pub prompt: bool,
    pub dir: Option<PathBuf>,
}

/// The layer says where a pane's shell stands, or that it no longer knows.
pub fn set_status(pane_id: PaneId, status: Option<PaneStatus>) {
    let mut all = STATUS.lock();
    if all.get(&pane_id) == status.as_ref() {
        return;
    }
    match status {
        Some(status) => {
            if all.len() > 512 {
                all.clear();
            }
            all.insert(pane_id, status);
        }
        None => {
            if let Some(old) = all.remove(&pane_id) {
                if let Some(dir) = old.dir {
                    write_later(Box::new(move || {
                        let _ = llembas_line::mark::remove(&dir, pane_id);
                    }));
                }
            }
            MARKS.lock().remove(&pane_id);
        }
    }
    drop(all);
    // the pane is looked at again: its input mark is of this record now
    changed();
}

/// The status of a pane whose shell is at a prompt, when its input mark is
/// to be written.
pub fn status_at_prompt(pane_id: PaneId) -> Option<PaneStatus> {
    STATUS
        .lock()
        .get(&pane_id)
        .filter(|status| status.prompt && status.dir.is_some())
        .cloned()
}

/// May what is typed in this pane be taken for a command line: its shell's
/// status record says it is at its prompt, or there is no record (a shell
/// integration without that part). A suggestion is drawn and taken, and the
/// AI asked, only then.
pub fn shell_at_prompt(pane_id: PaneId) -> bool {
    match STATUS.lock().get(&pane_id) {
        Some(status) => status.prompt,
        None => true,
    }
}

/// Write the input mark of a pane when what it says changed: whether
/// anything stands on the input line of the prompt this record is of.
pub fn mark_input(pane_id: PaneId, status: &PaneStatus, typed: bool) {
    let dir = match &status.dir {
        Some(dir) => dir,
        None => return,
    };
    let now = (status.id.clone(), status.seq, typed);
    let mut marks = MARKS.lock();
    if marks.get(&pane_id) == Some(&now) {
        return;
    }
    if marks.len() > 512 {
        marks.clear();
    }
    marks.insert(pane_id, now.clone());
    drop(marks);
    // written off the window's thread, in order with every other write
    let dir = dir.clone();
    write_later(Box::new(move || {
        let (id, seq, typed) = now;
        if let Err(err) = llembas_line::mark::write(&dir, pane_id, &id, seq, typed) {
            // no mark is no harm: LLeMbas then reads the prompt from the screen
            log::debug!("LLeMbas: the input mark could not be written: {:#}", err);
            MARKS.lock().remove(&pane_id);
        }
    }));
}

/// A file write of the terminal's own (an input mark, a line of the command
/// history): done by one thread of its own, in the order asked, so that the
/// window is never kept waiting by a disk.
type Job = Box<dyn FnOnce() + Send>;

lazy_static::lazy_static! {
    static ref WRITER: Mutex<Option<std::sync::mpsc::Sender<Job>>> = Mutex::new(None);
}

fn write_later(job: Job) {
    let mut writer = WRITER.lock();
    if writer.is_none() {
        let (tx, rx) = std::sync::mpsc::channel::<Job>();
        let spawned = std::thread::Builder::new()
            .name("llembas-writer".to_string())
            .spawn(move || {
                for job in rx {
                    job();
                }
            });
        if spawned.is_ok() {
            *writer = Some(tx);
        }
    }
    let job = match writer.as_ref() {
        Some(tx) => match tx.send(job) {
            Ok(()) => return,
            Err(std::sync::mpsc::SendError(job)) => job,
        },
        None => job,
    };
    // no thread for it: done here, as before
    *writer = None;
    drop(writer);
    job();
}

/// A word that stands at the cursor's row of a pane for as long as what it
/// says holds: LLeMbas waits for an answer, or a command that LLeMbas placed
/// at the prompt waits for the person. The layer sets it and takes it away.
#[derive(Debug, Clone, PartialEq)]
pub struct Hint {
    pub text: String,
    /// Drawn dimmed and only where nothing else is: beside what the row
    /// shows, or on the empty row below. It never covers a cell that shows
    /// something.
    pub gentle: bool,
    /// The pane whose state it tells (the display). When that pane is gone,
    /// so is the hint.
    pub source: Option<PaneId>,
}

/// Set the standing word of a pane, or take it away.
pub fn set_hint(pane_id: PaneId, hint: Option<Hint>) {
    let mut hints = HINTS.lock();
    let same = hints.get(&pane_id) == hint.as_ref();
    if same {
        return;
    }
    match hint {
        Some(hint) => {
            if hints.len() > 256 {
                hints.clear();
            }
            hints.insert(pane_id, hint);
        }
        None => {
            hints.remove(&pane_id);
        }
    }
    drop(hints);
    changed();
}

/// The standing word of a pane, while the pane it tells of is there.
pub fn hint(pane_id: PaneId) -> Option<Hint> {
    let mut hints = HINTS.lock();
    let hint = hints.get(&pane_id)?.clone();
    if let Some(source) = hint.source {
        let there = match mux::Mux::try_get() {
            Some(mux) => mux.get_pane(source).is_some(),
            None => false,
        };
        if !there {
            hints.remove(&pane_id);
            drop(hints);
            // what was drawn from it is to go too, not only once the pane
            // changes for another reason
            changed();
            return None;
        }
    }
    Some(hint)
}

/// The file of the terminal's own command history: in its own data
/// directory, the person's alone.
pub fn history_path() -> PathBuf {
    config::DATA_DIR.join("command-history")
}

/// Run `f` on the history, reading the file the first time and whenever the
/// size it is kept at changed.
fn with_commands<R>(f: impl FnOnce(&mut History) -> R) -> R {
    let max = OPTIONS.lock().history_max;
    let mut commands = COMMANDS.lock();
    let stale = match commands.as_ref() {
        Some(c) => c.max != max,
        None => true,
    };
    if stale {
        let history = match history::load(&history_path(), max) {
            Ok(history) => history,
            Err(err) => {
                log::warn!("LLeMbas: the command history could not be read: {:#}", err);
                History::new(max)
            }
        };
        *commands = Some(Commands { history, max });
    }
    match commands.as_mut() {
        Some(c) => f(&mut c.history),
        None => f(&mut History::new(0)),
    }
}

/// The rest of the newest command that starts with what is typed.
pub fn history_suggest(typed: &str) -> Option<String> {
    with_commands(|history| history.suggest(typed).map(|rest| rest.to_string()))
}

/// Remember a command that ran, in memory and in the file.
pub fn history_add(entry: Entry) {
    let kept = with_commands(|history| {
        if history.add(entry.clone()) {
            history.entries().last().cloned()
        } else {
            None
        }
    });
    if let Some(kept) = kept {
        write_later(Box::new(move || {
            if let Err(err) = history::append(&history_path(), &kept) {
                log::warn!(
                    "LLeMbas: the command history could not be written: {:#}",
                    err
                );
            }
        }));
        changed();
    }
}

/// Forget every command: in memory, and the file.
pub fn history_clear() {
    with_commands(|history| history.clear());
    // in order with the lines still being written: none comes after it
    write_later(Box::new(|| {
        if let Err(err) = history::remove(&history_path()) {
            log::warn!(
                "LLeMbas: the command history could not be removed: {:#}",
                err
            );
        }
    }));
    changed();
}

/// Is this the first time the command at this place of the pane's screen is
/// remembered? (The shell says once that a command ended; this guards against
/// taking the command before it a second time.)
pub fn first_time(pane_id: PaneId, row: StableRowIndex, col: usize) -> bool {
    let mut remembered = REMEMBERED.lock();
    if remembered.get(&pane_id) == Some(&(row, col)) {
        return false;
    }
    if remembered.len() > 512 {
        remembered.clear();
    }
    remembered.insert(pane_id, (row, col));
    true
}
