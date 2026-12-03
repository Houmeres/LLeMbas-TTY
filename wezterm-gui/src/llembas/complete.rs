//! LLeMbas TERM: the rest of a line asked of LLeMbas, for the suggestion after
//! the cursor when the AI's autocomplete is on.
//!
//! The line so far goes to `lembas complete --shell …` on its standard
//! input, off the window's own thread, after a pause in the typing; a request
//! that is no longer wanted is stopped. What comes back is a model's text: it
//! is cleaned to one plain line and only ever offered, never run.
//!
//! Whether a line is asked about, how the engine is run and what is kept of
//! each attempt for the person is `llembas_line::complete`, which is where
//! the tests are; this file gives it the pane and the thread.

use super::state;
use llembas_line::complete::{self, Log, Outcome, Poll, Request, Skip, Tracker};
use mux::pane::{CachePolicy, Pane, PaneId};
use mux::{Mux, MuxNotification};
use parking_lot::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime};

lazy_static::lazy_static! {
    static ref TRACKER: Mutex<Tracker> = Mutex::new(Tracker::default());
    /// The last attempts, for "LLeMbas: autocomplete status". In memory only.
    static ref LOG: Mutex<Log> = Mutex::new(Log::default());
}

/// The next request is the first after autocomplete was switched on or its
/// model changed: it is given longer.
static COLD: AtomicBool = AtomicBool::new(true);

/// The shell in front of a pane, as `lembas complete --shell` takes it;
/// `None` when the program in front is no shell (`ssh`, a database client,
/// an editor): what is typed there is not a command line of this machine.
/// The same shells as `SHELLS` in `llembas/lua/llembas/core.lua` that write
/// a command line the way bash, zsh or fish do.
pub fn shell_of(pane: &Arc<dyn Pane>) -> Option<&'static str> {
    let name = pane.get_foreground_process_name(CachePolicy::AllowStale)?;
    let base = name
        .rsplit(|c: char| c == '/' || c == '\\')
        .next()
        .unwrap_or("");
    match base.trim_start_matches('-') {
        "zsh" => Some("zsh"),
        "fish" => Some("fish"),
        "bash" | "sh" | "dash" | "ksh" | "mksh" => Some("bash"),
        _ => None,
    }
}

fn still_wanted(id: u64) -> bool {
    TRACKER.lock().still_wanted(id)
}

fn ask(id: u64, pane_id: PaneId, req: Request) {
    std::thread::sleep(Duration::from_millis(complete::PAUSE_MS));
    if !still_wanted(id) {
        return;
    }
    let at = SystemTime::now();
    let started = Instant::now();
    let (outcome, decisions) = complete::run_said(&req, &|| still_wanted(id));
    let took = started.elapsed().as_millis() as u64;
    if outcome == Outcome::Cancelled {
        // the person typed on: the newer line is asked about instead
        return;
    }
    // in the terminal's log (the debug overlay shows it), without the line
    match &outcome {
        Outcome::Suggestion(_) | Outcome::Nothing(_) => {
            log::debug!(
                "LLeMbas autocomplete: {} after {} ms",
                if outcome.rest().is_some() {
                    "a suggestion"
                } else {
                    "nothing"
                },
                took
            );
        }
        other => log::warn!("LLeMbas autocomplete ({}): {}", req.cli, other.sentence()),
    }
    if matches!(outcome, Outcome::Suggestion(_) | Outcome::Nothing(_)) {
        // the engine answered: the model is there
        COLD.store(false, Ordering::Relaxed);
    }
    let rest = outcome.rest();
    {
        let mut log = LOG.lock();
        log.attempt(at, &req.line, took, outcome);
        log.decisions(decisions);
    }
    TRACKER.lock().finish(id, pane_id, req.line, rest);
    state::changed();
    Mux::notify_from_any_thread(MuxNotification::PaneOutput(pane_id));
}

/// Nothing was asked about the line that is typed now, and why: for the
/// status.
pub fn skipped(why: Skip) {
    // what is true of nearly every line is not worth keeping in place of a
    // reason that says something
    if matches!(why, Skip::Off | Skip::Empty | Skip::NotAtEnd) {
        return;
    }
    LOG.lock().skip(SystemTime::now(), why);
}

/// What is on changed (the model, the directory's settings): a line that was
/// answered may be asked about again.
pub fn forget_answers(cold: bool) {
    TRACKER.lock().forget();
    if cold {
        COLD.store(true, Ordering::Relaxed);
    }
}

/// The terminal's side of the autocomplete in words, for the person.
pub fn status() -> String {
    let options = state::options();
    let mut text = LOG.lock().status(
        SystemTime::now(),
        &options.cli,
        &options.ac_model,
        options.ac_timeout_ms,
    );
    if COLD.load(Ordering::Relaxed) {
        text.push_str(&format!(
            "\nthe next request is given {} ms: the first after a change, for a model that may have to be loaded",
            complete::timeout_for(options.ac_timeout_ms, true)
        ));
    }
    if !options.ai_complete {
        text = format!(
            "The terminal is not asking now: AI autocomplete (or AI) is off.\n{}",
            text
        );
    }
    text
}

/// The rest of the line, when LLeMbas has answered for exactly this line.
/// Otherwise `None`, and LLeMbas is asked (once for a line): when the answer
/// comes the pane is drawn again. The caller has decided that the line is
/// asked about (`llembas_line::complete::decide`).
pub fn suggestion(
    pane: &Arc<dyn Pane>,
    typed: &str,
    options: &state::Options,
    cwd: String,
    shell: &'static str,
) -> Option<String> {
    let pane_id = pane.pane_id();
    let id = match TRACKER.lock().poll(pane_id, typed) {
        Poll::Answer(rest) => return rest,
        Poll::Waiting => return None,
        Poll::Start(id) => id,
    };
    let req = Request {
        cli: options.cli.clone(),
        shell: shell.to_string(),
        cwd,
        line: typed.to_string(),
        model: options.ac_model.clone(),
        timeout_ms: complete::timeout_for(options.ac_timeout_ms, COLD.load(Ordering::Relaxed)),
        version: config::llembas_term_version().to_string(),
        debug: options.ac_debug,
    };
    let spawned = std::thread::Builder::new()
        .name("llembas-complete".to_string())
        .spawn(move || ask(id, pane_id, req));
    if let Err(err) = spawned {
        log::warn!(
            "LLeMbas: could not start a thread to ask for a completion: {:#}",
            err
        );
        LOG.lock().attempt(
            SystemTime::now(),
            typed,
            0,
            Outcome::NotStarted(format!("no thread: {}", err)),
        );
    }
    None
}
