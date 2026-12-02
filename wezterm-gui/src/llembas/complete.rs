//! LLeMbas TTY: the rest of a line asked of LLeMbas, for the suggestion after
//! the cursor when the AI's autocomplete is on.
//!
//! The line so far goes to `lembas complete --shell …` on its standard
//! input, off the window's own thread, after a pause in the typing; a request
//! that is no longer wanted is stopped. What comes back is a model's text: it
//! is cleaned to one plain line (`llembas_line::suggest`) and only ever
//! offered, never run.

use super::state;
use llembas_line::suggest;
use mux::pane::{CachePolicy, Pane, PaneId};
use mux::{Mux, MuxNotification};
use parking_lot::Mutex;
use std::collections::HashMap;
use std::io::{Read, Write};
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// The pause in the typing before LLeMbas is asked.
const PAUSE: Duration = Duration::from_millis(350);
/// How long an answer is waited for.
const PATIENCE: Duration = Duration::from_secs(5);
/// The fewest characters a line must have to be asked about.
const MIN_CHARS: usize = 3;
const MAX_BYTES: usize = 2000;

#[derive(Default)]
struct Ai {
    next_id: u64,
    /// The request that is wanted now: the pane, the line, its number.
    wanted: Option<(PaneId, String, u64)>,
    /// The last answer for a pane: the line it was for, and the rest (or that
    /// there was none).
    answers: HashMap<PaneId, (String, Option<String>)>,
}

lazy_static::lazy_static! {
    static ref AI: Mutex<Ai> = Mutex::new(Ai::default());
}

/// The shell of a pane by its name, as `lembas complete --shell` takes it.
fn shell_of(pane: &Arc<dyn Pane>) -> &'static str {
    let name = pane
        .get_foreground_process_name(CachePolicy::AllowStale)
        .unwrap_or_default();
    let base = name
        .rsplit(|c: char| c == '/' || c == '\\')
        .next()
        .unwrap_or("");
    match base.trim_start_matches('-') {
        "zsh" => "zsh",
        "fish" => "fish",
        _ => "bash",
    }
}

fn still_wanted(id: u64) -> bool {
    matches!(&AI.lock().wanted, Some((_, _, wanted)) if *wanted == id)
}

fn finish(id: u64, pane_id: PaneId, typed: String, rest: Option<String>) {
    let mut ai = AI.lock();
    if matches!(&ai.wanted, Some((_, _, wanted)) if *wanted == id) {
        ai.wanted = None;
    }
    if ai.answers.len() > 256 {
        ai.answers.clear();
    }
    ai.answers.insert(pane_id, (typed, rest));
    drop(ai);
    state::changed();
    Mux::notify_from_any_thread(MuxNotification::PaneOutput(pane_id));
}

fn ask(
    id: u64,
    pane_id: PaneId,
    typed: String,
    cli: String,
    shell: &'static str,
    cwd: Option<String>,
) {
    std::thread::sleep(PAUSE);
    if !still_wanted(id) {
        return;
    }
    let mut command = Command::new(&cli);
    command.arg("complete").arg("--shell").arg(shell);
    if let Some(cwd) = &cwd {
        command.arg("--cwd").arg(cwd);
    }
    command
        .arg("--timeout-ms")
        .arg("2500")
        .env("LLEMBAS_TTY", config::llembas_tty_version())
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    let mut child = match command.spawn() {
        Ok(child) => child,
        Err(_) => {
            finish(id, pane_id, typed, None);
            return;
        }
    };
    if let Some(mut stdin) = child.stdin.take() {
        let _ = stdin.write_all(typed.as_bytes());
    }
    let started = Instant::now();
    let ok = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status.success(),
            Ok(None) => {}
            Err(_) => break false,
        }
        let wanted = still_wanted(id);
        if !wanted || started.elapsed() > PATIENCE {
            let _ = child.kill();
            let _ = child.wait();
            if wanted {
                finish(id, pane_id, typed, None);
            }
            return;
        }
        std::thread::sleep(Duration::from_millis(25));
    };
    let mut answer = String::new();
    if ok {
        if let Some(out) = child.stdout.take() {
            let _ = out.take(8192).read_to_string(&mut answer);
        }
    }
    let rest = suggest::clean_completion(&answer, &typed);
    finish(id, pane_id, typed, rest);
}

/// The rest of the line, when LLeMbas has answered for exactly this line.
/// Otherwise `None`, and LLeMbas is asked (once for a line): when the answer
/// comes the pane is drawn again.
pub fn suggestion(
    pane: &Arc<dyn Pane>,
    typed: &str,
    cli: &str,
    cwd: Option<String>,
) -> Option<String> {
    if typed.starts_with(' ') || typed.len() > MAX_BYTES || typed.chars().count() < MIN_CHARS {
        return None;
    }
    let pane_id = pane.pane_id();
    let mut ai = AI.lock();
    if let Some((line, rest)) = ai.answers.get(&pane_id) {
        if line == typed {
            return rest.clone();
        }
    }
    if let Some((p, line, _)) = &ai.wanted {
        if *p == pane_id && line == typed {
            return None;
        }
    }
    ai.next_id += 1;
    let id = ai.next_id;
    ai.wanted = Some((pane_id, typed.to_string(), id));
    drop(ai);

    let shell = shell_of(pane);
    let typed = typed.to_string();
    let cli = cli.to_string();
    let spawned = std::thread::Builder::new()
        .name("llembas-complete".to_string())
        .spawn(move || ask(id, pane_id, typed, cli, shell, cwd));
    if let Err(err) = spawned {
        log::warn!(
            "LLeMbas: could not start a thread to ask for a completion: {:#}",
            err
        );
    }
    None
}
