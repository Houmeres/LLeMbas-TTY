//! Asking LLeMbas for the rest of a line: whether to ask, what is asked, how
//! the engine is run, and what is remembered of it for the person.
//!
//! Nothing here knows a pane or a window. The window's side gives plain
//! values (what is typed, what is on) and gets back a decision; the engine is
//! run here too, with nothing but the standard library, so that the whole way
//! from "a line was typed" to "this is what the engine was given" is tested
//! without a terminal.
//!
//! What comes back from the engine is a model's text: it is cleaned to one
//! plain line ([`crate::suggest`]) and only ever offered, never run.

use crate::{secret, suggest};
use std::collections::{HashMap, VecDeque};
use std::io::{Read, Write};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant, SystemTime};

/// The pause in the typing before LLeMbas is asked, in milliseconds.
pub const PAUSE_MS: u64 = 350;
/// The fewest characters a line must have to be asked about.
pub const MIN_CHARS: usize = 3;
/// The most bytes of a line that is asked about.
pub const MAX_BYTES: usize = 2000;
/// How long the engine is given for an answer when nothing else is said. A
/// model that runs on the person's own machine may have to be loaded for the
/// first answer, and an engine that is stopped before that never loads it.
pub const TIMEOUT_MS_DEFAULT: u64 = 8_000;
/// What the first request gets after autocomplete was switched on or its
/// model changed: the model may not be loaded yet.
pub const TIMEOUT_MS_COLD: u64 = 20_000;
/// What the engine starts a line with that says one of its decisions
/// (`--debug`): lengths and names, never the line.
pub const DEBUG_PREFIX: &str = "lembas complete: debug: ";
pub const TIMEOUT_MS_MIN: u64 = 500;
/// The most the engine itself accepts.
pub const TIMEOUT_MS_MAX: u64 = 30_000;
/// How much longer than its own timeout the engine is waited for before it
/// is stopped: its start, and its saying that it gave up.
pub const GRACE_MS: u64 = 2_000;
/// How many attempts are remembered for the person.
pub const ATTEMPTS: usize = 8;

/// The timeout as it is used: what was asked for, within what the engine
/// takes; `0` is "nothing was said".
pub fn clamp_timeout(ms: u64) -> u64 {
    if ms == 0 {
        TIMEOUT_MS_DEFAULT
    } else {
        ms.clamp(TIMEOUT_MS_MIN, TIMEOUT_MS_MAX)
    }
}

/// The timeout of one request: the first after a change is given longer.
pub fn timeout_for(ms: u64, cold: bool) -> u64 {
    let timeout = clamp_timeout(ms);
    if cold {
        timeout.max(TIMEOUT_MS_COLD)
    } else {
        timeout
    }
}

/// Why LLeMbas is not asked about a line.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Skip {
    /// The AI's autocomplete is off (or AI is).
    Off,
    /// No LLeMbas CLI was found.
    NoEngine,
    /// The pane is private.
    Private,
    /// The pane's shell is not on this machine.
    NotThisMachine,
    /// The pane's shell is not at its prompt (its status record says a
    /// command runs): what is typed now is that command's, not a command line.
    NotAtPrompt,
    /// The program in front of the pane is not a shell (`ssh`, a database
    /// client, an editor): its input is not a command line of this machine.
    NotAShell,
    /// The cursor is not at the end of the line.
    NotAtEnd,
    /// Nothing is typed.
    Empty,
    /// The line starts with a space: by the shells' own custom such a line is
    /// not for remembering, and it is not sent anywhere either.
    LeadingSpace,
    TooShort,
    TooLong,
    /// The line looks as if it holds a secret ([`crate::secret`]): a
    /// password, a token, a key. It is not sent anywhere.
    Secret,
    /// The terminal's own history had a suggestion: that one is shown.
    History,
}

impl Skip {
    /// In words, for the person.
    pub fn sentence(self) -> &'static str {
        match self {
            Skip::Off => "AI autocomplete is off",
            Skip::NoEngine => "the LLeMbas CLI (lembas) was not found",
            Skip::Private => "the pane is private",
            Skip::NotThisMachine => {
                "the pane's shell is not on this machine (another domain, or its directory names another host)"
            }
            Skip::NotAtPrompt => "the shell was not at its prompt (a command was running)",
            Skip::NotAShell => "the program in front of the pane is not a shell",
            Skip::NotAtEnd => "the cursor was not at the end of the line",
            Skip::Empty => "nothing was typed",
            Skip::LeadingSpace => "the line starts with a space",
            Skip::TooShort => "the line was shorter than 3 characters",
            Skip::TooLong => "the line was too long",
            Skip::Secret => secret::SENTENCE,
            Skip::History => "your own command history had a suggestion, and that one is shown",
        }
    }
}

/// What the window's side knows when a line could be asked about.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Conditions {
    /// The AI's autocomplete is on (and AI is).
    pub on: bool,
    /// A LLeMbas CLI was found.
    pub engine: bool,
    pub private: bool,
    /// The pane's shell is on this machine.
    pub this_machine: bool,
    /// The cursor is at the end of the input line.
    pub at_end: bool,
    /// The terminal's own history has a suggestion for the line.
    pub history: bool,
    /// The pane's shell is at its prompt, as its status record says (or
    /// there is no record: a shell integration without that part).
    pub at_prompt: bool,
    /// The program in front of the pane is a shell.
    pub shell: bool,
}

/// Is LLeMbas asked about this line? `Ok` with the line as it is asked, or
/// why not. The first reason that holds is given, the switch first: with
/// autocomplete off nothing else is looked at.
pub fn decide<'a>(c: &Conditions, typed: &'a str) -> Result<&'a str, Skip> {
    if !c.on {
        return Err(Skip::Off);
    }
    if !c.engine {
        return Err(Skip::NoEngine);
    }
    if c.private {
        return Err(Skip::Private);
    }
    if !c.at_prompt {
        return Err(Skip::NotAtPrompt);
    }
    if !c.shell {
        return Err(Skip::NotAShell);
    }
    if !c.at_end {
        return Err(Skip::NotAtEnd);
    }
    if typed.trim().is_empty() {
        return Err(Skip::Empty);
    }
    if typed.starts_with(' ') {
        return Err(Skip::LeadingSpace);
    }
    if typed.chars().count() < MIN_CHARS {
        return Err(Skip::TooShort);
    }
    if typed.len() > MAX_BYTES || typed.chars().any(|c| c == '\n' || c == '\r') {
        return Err(Skip::TooLong);
    }
    // before anything else could send it: a line that looks as if it holds a
    // secret never reaches the engine, whatever else is on
    if secret::looks_secret(typed) {
        return Err(Skip::Secret);
    }
    if c.history {
        return Err(Skip::History);
    }
    if !c.this_machine {
        return Err(Skip::NotThisMachine);
    }
    Ok(typed)
}

/// The directory in the path of a `file://` URL, as a pane's shell reported
/// it (OSC 7): percent-decoded, absolute, plain text. `None` when it is not
/// that.
///
/// The shell integration writes `file://<host><directory>`. A URL library's
/// own "to a file path" refuses every URL that names a host, so the path is
/// decoded here and the host is compared by [`same_host`].
pub fn dir_of_url_path(path: &str) -> Option<String> {
    let bytes = path.as_bytes();
    let mut out: Vec<u8> = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            let hex = |b: u8| (b as char).to_digit(16);
            if let (Some(hi), Some(lo)) = (hex(bytes[i + 1]), hex(bytes[i + 2])) {
                out.push((hi * 16 + lo) as u8);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    let dir = String::from_utf8(out).ok()?;
    if !dir.starts_with('/') || dir.chars().any(|c| c.is_control()) {
        return None;
    }
    Some(dir)
}

/// Is `host`, as a pane's shell named it, the machine called `mine`? An empty
/// host and `localhost` are this machine; otherwise the names are compared
/// without case, whole or by their first label (`box` is `box.example.org`).
pub fn same_host(host: &str, mine: Option<&str>) -> bool {
    let host = host.to_lowercase();
    if host.is_empty() || host == "localhost" {
        return true;
    }
    match mine {
        Some(mine) => {
            let mine = mine.to_lowercase();
            let short = |s: &str| s.split('.').next().unwrap_or("").to_string();
            mine == host || short(&mine) == short(&host)
        }
        None => false,
    }
}

/// What the tracker says of a line.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Poll {
    /// The engine answered for exactly this line: the rest, or that there is none.
    Answer(Option<String>),
    /// It is being asked.
    Waiting,
    /// It is to be asked now: the number of the request.
    Start(u64),
}

/// Which request is wanted now, and the last answer for each pane. One
/// request at a time: a newer line takes the place of an older one, whose
/// request is then stopped.
#[derive(Debug, Default)]
pub struct Tracker {
    next_id: u64,
    wanted: Option<(usize, String, u64)>,
    answers: HashMap<usize, (String, Option<String>)>,
}

impl Tracker {
    pub fn poll(&mut self, pane: usize, typed: &str) -> Poll {
        if let Some((line, rest)) = self.answers.get(&pane) {
            if line == typed {
                return Poll::Answer(rest.clone());
            }
        }
        if let Some((p, line, _)) = &self.wanted {
            if *p == pane && line == typed {
                return Poll::Waiting;
            }
        }
        self.next_id += 1;
        self.wanted = Some((pane, typed.to_string(), self.next_id));
        Poll::Start(self.next_id)
    }

    pub fn still_wanted(&self, id: u64) -> bool {
        matches!(&self.wanted, Some((_, _, wanted)) if *wanted == id)
    }

    /// The request ended: what it gave is the answer for that line.
    pub fn finish(&mut self, id: u64, pane: usize, typed: String, rest: Option<String>) {
        if self.still_wanted(id) {
            self.wanted = None;
        }
        if self.answers.len() > 256 {
            self.answers.clear();
        }
        self.answers.insert(pane, (typed, rest));
    }

    /// Forget every answer: what is on changed (another model, another
    /// directory's settings), so a line may be asked about again.
    pub fn forget(&mut self) {
        self.answers.clear();
    }
}

/// One request to the engine.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Request {
    /// The path of the LLeMbas CLI.
    pub cli: String,
    /// `bash`, `zsh` or `fish`.
    pub shell: String,
    /// The pane's directory: absolute. The engine refuses a request without one.
    pub cwd: String,
    /// The line so far.
    pub line: String,
    /// The autocomplete model chosen in the terminal; empty for the engine's own choice.
    pub model: String,
    pub timeout_ms: u64,
    /// The terminal's version, as the engine's environment says it (`LLEMBAS_TERM`).
    pub version: String,
    /// Ask the engine to say each of its decisions (`--debug`): only of an
    /// engine that knows the option.
    pub debug: bool,
}

/// THE command line of a completion, in one place: what follows the CLI's path.
pub fn args(req: &Request) -> Vec<String> {
    let mut args = vec![
        "complete".to_string(),
        "--shell".to_string(),
        req.shell.clone(),
        "--cwd".to_string(),
        req.cwd.clone(),
        "--timeout-ms".to_string(),
        clamp_timeout(req.timeout_ms).to_string(),
    ];
    if !req.model.is_empty() {
        args.push("--model".to_string());
        args.push(req.model.clone());
    }
    if req.debug {
        args.push("--debug".to_string());
    }
    args
}

/// How a request ended.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    /// The rest of the line.
    Suggestion(String),
    /// The engine ran and suggested nothing; with what it said about that, if anything.
    Nothing(String),
    /// The engine ended with an error: its sentence.
    Failed(String),
    /// No answer in this many milliseconds: the engine was stopped.
    TimedOut(u64),
    /// The line changed while the engine was asked: it was stopped.
    Cancelled,
    /// The engine could not be started: why.
    NotStarted(String),
}

impl Outcome {
    /// The rest of the line this gave, if any.
    pub fn rest(&self) -> Option<String> {
        match self {
            Outcome::Suggestion(rest) => Some(rest.clone()),
            _ => None,
        }
    }

    /// In words, for the person.
    pub fn sentence(&self) -> String {
        match self {
            Outcome::Suggestion(rest) => format!("a suggestion: {}", shorten(rest, 60)),
            Outcome::Nothing(said) if said.is_empty() => "nothing was suggested".to_string(),
            Outcome::Nothing(said) => format!("nothing was suggested ({})", said),
            Outcome::Failed(said) => format!("an error: {}", said),
            Outcome::TimedOut(ms) => {
                format!("no answer in {} ms: the engine was stopped", ms)
            }
            Outcome::Cancelled => "stopped: the line changed".to_string(),
            Outcome::NotStarted(why) => format!("the engine could not be started: {}", why),
        }
    }
}

/// One plain line of at most `max` characters, for showing to the person.
pub fn shorten(text: &str, max: usize) -> String {
    let line = text.lines().next().unwrap_or("");
    let plain: String = line.chars().filter(|c| !c.is_control()).collect();
    let plain = plain.trim();
    if plain.chars().count() <= max {
        return plain.to_string();
    }
    let mut out: String = plain.chars().take(max.saturating_sub(1)).collect();
    out.push('\u{2026}');
    out
}

fn read_some(source: Option<impl Read + Send + 'static>) -> std::sync::mpsc::Receiver<String> {
    let (tx, rx) = std::sync::mpsc::channel();
    if let Some(source) = source {
        // On a thread of its own: a pipe that fills would otherwise hold the
        // engine, and a pipe that something else keeps open would hold us.
        let _ = std::thread::Builder::new()
            .name("llembas-complete-read".to_string())
            .spawn(move || {
                let mut bytes = Vec::new();
                let _ = source.take(8192).read_to_end(&mut bytes);
                let _ = tx.send(String::from_utf8_lossy(&bytes).into_owned());
            });
    }
    rx
}

/// Run the engine for one request and wait for it. `wanted` is asked again
/// and again: when it says no, the engine is stopped.
///
/// The line goes to the engine's standard input, which is then closed (the
/// engine reads to its end). `LLEMBAS_TERM` is set, as in every pane. What
/// the engine writes to its standard error is kept: it is the sentence that
/// says why there is no suggestion.
#[cfg(test)]
pub fn run(req: &Request, wanted: &dyn Fn() -> bool) -> Outcome {
    run_said(req, wanted).0
}

/// [`run`], and with it what the engine said of its decisions (`--debug`),
/// a line each, for the person.
pub fn run_said(req: &Request, wanted: &dyn Fn() -> bool) -> (Outcome, Vec<String>) {
    let mut decisions = Vec::new();
    let outcome = run_inner(req, wanted, &mut decisions);
    (outcome, decisions)
}

fn run_inner(req: &Request, wanted: &dyn Fn() -> bool, decisions: &mut Vec<String>) -> Outcome {
    let timeout = clamp_timeout(req.timeout_ms);
    let mut command = Command::new(&req.cli);
    command
        .args(args(req))
        .env("LLEMBAS_TERM", &req.version)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let mut child = match command.spawn() {
        Ok(child) => child,
        Err(err) => return Outcome::NotStarted(format!("{}: {}", req.cli, err)),
    };
    if let Some(mut stdin) = child.stdin.take() {
        let _ = stdin.write_all(req.line.as_bytes());
        // dropped here: the engine sees the end of its input
    }
    let stdout = read_some(child.stdout.take());
    let stderr = read_some(child.stderr.take());
    let patience = Duration::from_millis(timeout + GRACE_MS);
    let started = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) => {}
            Err(err) => {
                let _ = child.kill();
                let _ = child.wait();
                return Outcome::Failed(format!("the engine could not be waited for: {}", err));
            }
        }
        let still = wanted();
        if !still || started.elapsed() > patience {
            let _ = child.kill();
            let _ = child.wait();
            return if still {
                Outcome::TimedOut(timeout + GRACE_MS)
            } else {
                Outcome::Cancelled
            };
        }
        std::thread::sleep(Duration::from_millis(25));
    };
    let wait = Duration::from_millis(500);
    let answer = stdout.recv_timeout(wait).unwrap_or_default();
    // The engine's decisions apart from its sentence: the first line that
    // is not one of them.
    let mut said = String::new();
    for line in stderr.recv_timeout(wait).unwrap_or_default().lines() {
        match line.strip_prefix(DEBUG_PREFIX) {
            Some(decision) => {
                if decisions.len() < 16 {
                    decisions.push(shorten(decision, 160));
                }
            }
            None => {
                if said.is_empty() {
                    said = shorten(line, 200);
                }
            }
        }
    }
    if !status.success() {
        return Outcome::Failed(if said.is_empty() {
            match status.code() {
                Some(code) => format!("the engine ended with status {}", code),
                None => "the engine was stopped by a signal".to_string(),
            }
        } else {
            said
        });
    }
    match suggest::clean_completion(&answer, &req.line) {
        Some(rest) => Outcome::Suggestion(rest),
        None => Outcome::Nothing(said),
    }
}

/// One attempt, as it is remembered for the person. In memory only.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Attempt {
    pub at: SystemTime,
    /// The line that was asked about, shortened.
    pub line: String,
    pub took_ms: u64,
    pub outcome: Outcome,
}

/// The last few attempts, and the last reason nothing was asked.
#[derive(Debug, Default)]
pub struct Log {
    /// What the engine said of its decisions at the newest attempt.
    decisions: Vec<String>,
    attempts: VecDeque<Attempt>,
    skipped: Option<(SystemTime, Skip)>,
}

fn ago(now: SystemTime, at: SystemTime) -> String {
    let secs = now.duration_since(at).map(|d| d.as_secs()).unwrap_or(0);
    if secs < 90 {
        format!("{} s ago", secs)
    } else if secs < 5400 {
        format!("{} min ago", secs / 60)
    } else {
        format!("{} h ago", secs / 3600)
    }
}

impl Log {
    pub fn attempt(&mut self, at: SystemTime, line: &str, took_ms: u64, outcome: Outcome) {
        if self.attempts.len() >= ATTEMPTS {
            self.attempts.pop_front();
        }
        self.attempts.push_back(Attempt {
            at,
            line: shorten(line, 40),
            took_ms,
            outcome,
        });
    }

    /// What the engine said of its decisions at the attempt just kept.
    pub fn decisions(&mut self, lines: Vec<String>) {
        self.decisions = lines;
    }

    pub fn skip(&mut self, at: SystemTime, why: Skip) {
        self.skipped = Some((at, why));
    }

    #[cfg(test)]
    pub fn attempts(&self) -> impl Iterator<Item = &Attempt> {
        self.attempts.iter()
    }

    /// What the terminal's side of the autocomplete knows, in words: the
    /// engine and model it would use, and what the last attempts gave.
    pub fn status(&self, now: SystemTime, engine: &str, model: &str, timeout_ms: u64) -> String {
        let mut lines = Vec::new();
        lines.push(if engine.is_empty() {
            "engine: the LLeMbas CLI (lembas) was not found".to_string()
        } else {
            format!("engine: {}", engine)
        });
        lines.push(if model.is_empty() {
            "model: the LLeMbas CLI's own choice (none is chosen in the terminal)".to_string()
        } else {
            format!("model: {}", model)
        });
        lines.push(format!(
            "asked after a pause of {} ms in the typing; the engine is given {} ms",
            PAUSE_MS,
            clamp_timeout(timeout_ms)
        ));
        if self.attempts.is_empty() {
            lines.push("asked: not yet, since the terminal started".to_string());
        } else {
            lines.push("asked, the newest last:".to_string());
            for a in &self.attempts {
                lines.push(format!(
                    "  {}, for \"{}\", after {} ms: {}",
                    ago(now, a.at),
                    a.line,
                    a.took_ms,
                    a.outcome.sentence()
                ));
            }
        }
        if !self.decisions.is_empty() {
            lines.push("the engine, at the newest of them:".to_string());
            for d in &self.decisions {
                lines.push(format!("  {}", d));
            }
        }
        if let Some((at, why)) = &self.skipped {
            lines.push(format!(
                "last not asked {}: {}",
                ago(now, *at),
                why.sentence()
            ));
        }
        lines.join("\n")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn all_on() -> Conditions {
        Conditions {
            on: true,
            engine: true,
            private: false,
            this_machine: true,
            at_end: true,
            history: false,
            at_prompt: true,
            shell: true,
        }
    }

    #[test]
    fn when_a_line_is_asked_about() {
        let c = all_on();
        assert_eq!(decide(&c, "git che"), Ok("git che"));
        assert_eq!(decide(&c, "ls "), Ok("ls "));
        assert_eq!(decide(&c, "ls"), Err(Skip::TooShort));
        assert_eq!(decide(&c, ""), Err(Skip::Empty));
        assert_eq!(decide(&c, "   "), Err(Skip::Empty));
        assert_eq!(decide(&c, " secret thing"), Err(Skip::LeadingSpace));
        let long: String = std::iter::repeat('x').take(MAX_BYTES + 1).collect();
        assert_eq!(decide(&c, &long), Err(Skip::TooLong));
        assert_eq!(decide(&c, "a\nb c"), Err(Skip::TooLong), "one line only");
    }

    #[test]
    fn a_line_that_holds_a_secret_is_never_asked_about() {
        let c = all_on();
        for line in [
            "export GITHUB_TOKEN=abc123",
            "mysql -u root -pS3cretWord shop",
            "curl -H 'Authorization: Bearer abc123def456' https://example.org",
            "git clone https://alice:hunter2@example.org/repo.git",
            "cli --password hunter2",
            "cli --token abc123",
        ] {
            assert_eq!(decide(&c, line), Err(Skip::Secret), "{}", line);
        }
        // also when the history would have had a suggestion for it
        let with_history = Conditions { history: true, ..c };
        assert_eq!(
            decide(&with_history, "export GITHUB_TOKEN=abc123"),
            Err(Skip::Secret)
        );
        // the name alone is not the secret
        assert_eq!(
            decide(&c, "export GITHUB_TOKEN="),
            Ok("export GITHUB_TOKEN=")
        );
        assert_eq!(
            Skip::Secret.sentence(),
            "the line looks like it holds a secret"
        );
        let mut log = Log::default();
        log.skip(SystemTime::UNIX_EPOCH, Skip::Secret);
        let status = log.status(SystemTime::UNIX_EPOCH, "/bin/lembas", "", 0);
        assert!(
            status.contains("not asked")
                && status.contains("the line looks like it holds a secret"),
            "{}",
            status
        );
        assert!(!status.contains("abc123"), "and never the line itself");
    }

    #[test]
    fn what_keeps_a_line_from_being_asked_about() {
        let typed = "git che";
        let with = |f: &dyn Fn(&mut Conditions)| {
            let mut c = all_on();
            f(&mut c);
            decide(&c, typed)
        };
        assert_eq!(with(&|c| c.on = false), Err(Skip::Off));
        assert_eq!(with(&|c| c.engine = false), Err(Skip::NoEngine));
        assert_eq!(with(&|c| c.private = true), Err(Skip::Private));
        assert_eq!(with(&|c| c.at_end = false), Err(Skip::NotAtEnd));
        assert_eq!(with(&|c| c.history = true), Err(Skip::History));
        assert_eq!(with(&|c| c.this_machine = false), Err(Skip::NotThisMachine));
        assert_eq!(with(&|c| c.at_prompt = false), Err(Skip::NotAtPrompt));
        assert_eq!(with(&|c| c.shell = false), Err(Skip::NotAShell));
        // the switch is looked at first: with it off nothing else is said
        let off = Conditions {
            on: false,
            engine: false,
            private: true,
            this_machine: false,
            at_end: false,
            history: true,
            at_prompt: false,
            shell: false,
        };
        assert_eq!(decide(&off, ""), Err(Skip::Off));
        // every reason has its sentence
        for skip in [
            Skip::Off,
            Skip::NoEngine,
            Skip::Private,
            Skip::NotThisMachine,
            Skip::NotAtPrompt,
            Skip::NotAShell,
            Skip::NotAtEnd,
            Skip::Empty,
            Skip::LeadingSpace,
            Skip::TooShort,
            Skip::TooLong,
            Skip::Secret,
            Skip::History,
        ] {
            assert!(!skip.sentence().is_empty());
        }
    }

    #[test]
    fn the_directory_a_shell_reported() {
        // what the shell integration writes: file://<host><directory>
        assert_eq!(
            dir_of_url_path("/home/person/project"),
            Some("/home/person/project".to_string())
        );
        assert_eq!(
            dir_of_url_path("/home/person/my%20project/%C3%A9t%C3%A9"),
            Some("/home/person/my project/\u{e9}t\u{e9}".to_string())
        );
        assert_eq!(
            dir_of_url_path("/100%/x"),
            Some("/100%/x".to_string()),
            "a percent sign that starts no escape stays"
        );
        assert_eq!(dir_of_url_path("/a%2"), Some("/a%2".to_string()));
        assert_eq!(dir_of_url_path("/a%41"), Some("/aA".to_string()));
        assert_eq!(dir_of_url_path(""), None);
        assert_eq!(dir_of_url_path("relative/dir"), None);
        assert_eq!(dir_of_url_path("/a%0Ab"), None, "no control character");
        assert_eq!(dir_of_url_path("/a%FF"), None, "not text");
    }

    #[test]
    fn whose_machine_a_directory_is_on() {
        assert!(same_host("", None));
        assert!(same_host("localhost", None));
        assert!(same_host("workstation", Some("workstation")));
        assert!(same_host("Workstation", Some("workstation")));
        assert!(same_host("workstation.example.org", Some("workstation")));
        assert!(same_host("workstation", Some("workstation.example.org")));
        assert!(!same_host("laptop", Some("workstation")));
        assert!(!same_host("laptop", None));
    }

    #[test]
    fn one_request_at_a_time() {
        let mut t = Tracker::default();
        let first = match t.poll(1, "git che") {
            Poll::Start(id) => id,
            other => panic!("expected a start, got {:?}", other),
        };
        assert!(t.still_wanted(first));
        assert_eq!(t.poll(1, "git che"), Poll::Waiting, "asked once for a line");
        // the person types on: the older request is no longer wanted
        let second = match t.poll(1, "git chec") {
            Poll::Start(id) => id,
            other => panic!("expected a start, got {:?}", other),
        };
        assert!(!t.still_wanted(first));
        assert!(t.still_wanted(second));
        t.finish(
            second,
            1,
            "git chec".to_string(),
            Some("kout main".to_string()),
        );
        assert!(!t.still_wanted(second));
        assert_eq!(
            t.poll(1, "git chec"),
            Poll::Answer(Some("kout main".to_string()))
        );
        // an answer is for exactly its line
        assert!(matches!(t.poll(1, "git check"), Poll::Start(_)));
        // "nothing" is an answer too: the line is not asked about again
        let third = match t.poll(2, "xyz") {
            Poll::Start(id) => id,
            other => panic!("expected a start, got {:?}", other),
        };
        t.finish(third, 2, "xyz".to_string(), None);
        assert_eq!(t.poll(2, "xyz"), Poll::Answer(None));
        // until what is on changes
        t.forget();
        assert!(matches!(t.poll(2, "xyz"), Poll::Start(_)));
    }

    fn request(cli: &str) -> Request {
        Request {
            cli: cli.to_string(),
            shell: "bash".to_string(),
            cwd: "/home/person/my project".to_string(),
            line: "git che".to_string(),
            model: String::new(),
            timeout_ms: 0,
            version: "1.2.3".to_string(),
            debug: false,
        }
    }

    #[test]
    fn the_command_line_of_a_completion() {
        let mut req = request("/opt/lembas");
        assert_eq!(
            args(&req),
            [
                "complete",
                "--shell",
                "bash",
                "--cwd",
                "/home/person/my project",
                "--timeout-ms",
                "8000"
            ]
        );
        req.model = "local/fast".to_string();
        req.timeout_ms = 99_999;
        let a = args(&req);
        assert_eq!(a[a.len() - 2..], ["--model", "local/fast"]);
        assert_eq!(a[6], "30000", "no more than the engine takes");
        req.debug = true;
        assert_eq!(args(&req).last().map(|s| s.as_str()), Some("--debug"));
        assert_eq!(clamp_timeout(1), TIMEOUT_MS_MIN);
        // the first request after a change is given longer
        assert_eq!(timeout_for(0, false), 8000);
        assert_eq!(timeout_for(0, true), 20_000);
        assert_eq!(timeout_for(25_000, true), 25_000);
        assert_eq!(clamp_timeout(4000), 4000);
    }

    #[test]
    fn what_is_remembered_for_the_person() {
        let mut log = Log::default();
        let t0 = SystemTime::UNIX_EPOCH + Duration::from_secs(1_000_000);
        let now = t0 + Duration::from_secs(12);
        let empty = log.status(now, "", "", 0);
        assert!(empty.contains("was not found"), "{}", empty);
        assert!(empty.contains("the LLeMbas CLI's own choice"), "{}", empty);
        assert!(empty.contains("not yet"), "{}", empty);

        log.attempt(t0, "git che", 420, Outcome::Suggestion("ckout main".into()));
        log.attempt(t0, "kubectl get", 12_000, Outcome::TimedOut(12_000));
        log.attempt(
            t0,
            "docker ru",
            80,
            Outcome::Failed("lembas complete: not logged in".into()),
        );
        log.skip(t0, Skip::History);
        let status = log.status(now, "/opt/lembas", "local/fast", 4000);
        assert!(status.contains("engine: /opt/lembas"), "{}", status);
        assert!(status.contains("model: local/fast"), "{}", status);
        assert!(status.contains("given 4000 ms"), "{}", status);
        assert!(
            status.contains("12 s ago, for \"git che\", after 420 ms: a suggestion: ckout main"),
            "{}",
            status
        );
        assert!(status.contains("no answer in 12000 ms"), "{}", status);
        assert!(status.contains("an error: lembas complete: not logged in"));
        assert!(status.contains("last not asked 12 s ago: your own command history"));

        // no more than a few are kept, the oldest go
        for i in 0..20 {
            log.attempt(
                t0,
                &format!("line {}", i),
                1,
                Outcome::Nothing(String::new()),
            );
        }
        assert_eq!(log.attempts().count(), ATTEMPTS);
        assert_eq!(log.attempts().next().unwrap().line, "line 12");
        // nothing that could act on a terminal is kept of a line or an answer
        assert_eq!(shorten("a\u{1b}[31mb\nsecond", 60), "a[31mb");
        assert_eq!(shorten("abcdefgh", 4), "abc\u{2026}");
    }

    /// The engine is run for real, with a stand-in for `lembas`: a script
    /// that writes down what it was given. One test, one stand-in after the
    /// other: a file that was just written is run by this thread alone.
    #[cfg(unix)]
    #[test]
    fn the_engine_as_it_is_run() {
        use std::os::unix::fs::PermissionsExt;
        use std::path::PathBuf;

        let dir = std::env::temp_dir().join(format!(
            "llembas-line-complete-{}-{}",
            std::process::id(),
            SystemTime::now()
                .duration_since(SystemTime::UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0)
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let stand_in = |name: &str, body: &str| -> PathBuf {
            let path = dir.join(name);
            std::fs::write(&path, format!("#!/bin/sh\n{}\n", body)).unwrap();
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o700)).unwrap();
            path
        };
        let read =
            |name: &str| -> String { std::fs::read_to_string(dir.join(name)).unwrap_or_default() };
        let cli = |path: &PathBuf| path.to_str().unwrap().to_string();
        let always = || true;

        // 1. What the engine is given: its arguments one by one, the line on
        //    its standard input and then the end of it, LLEMBAS_TERM.
        let recorder = stand_in(
            "lembas-records",
            &format!(
                "d='{}'\nfor a in \"$@\"; do printf '%s\\n' \"$a\"; done > \"$d/argv\"\n\
                 cat > \"$d/stdin\"\nprintf '%s' \"${{LLEMBAS_TERM-unset}}\" > \"$d/env\"\n\
                 printf 'git checkout main\\n'",
                dir.display()
            ),
        );
        let mut req = request(&cli(&recorder));
        req.model = "local/fast".to_string();
        req.timeout_ms = 4000;
        assert_eq!(
            run(&req, &always),
            Outcome::Suggestion("ckout main".to_string()),
            "the line repeated by the model is not offered twice"
        );
        assert_eq!(
            read("argv"),
            "complete\n--shell\nbash\n--cwd\n/home/person/my project\n--timeout-ms\n4000\n--model\nlocal/fast\n"
        );
        assert_eq!(
            read("stdin"),
            "git che",
            "the line, and the end of the input: the stand-in's cat came back"
        );
        assert_eq!(read("env"), "1.2.3");

        // 2. Nothing suggested, with what the engine said of it.
        let quiet = stand_in(
            "lembas-quiet",
            "cat > /dev/null\necho 'lembas complete: no suggestion in 4000 ms' >&2",
        );
        assert_eq!(
            run(&request(&cli(&quiet)), &always),
            Outcome::Nothing("lembas complete: no suggestion in 4000 ms".to_string())
        );

        // 3. An error is the engine's own sentence, never silence.
        let failing = stand_in(
            "lembas-fails",
            "cat > /dev/null\necho 'lembas complete: --cwd must be an absolute directory' >&2\necho 'usage: ...' >&2\nexit 2",
        );
        assert_eq!(
            run(&request(&cli(&failing)), &always),
            Outcome::Failed("lembas complete: --cwd must be an absolute directory".to_string())
        );
        let silent = stand_in("lembas-silent", "exit 3");
        assert_eq!(
            run(&request(&cli(&silent)), &always),
            Outcome::Failed("the engine ended with status 3".to_string())
        );

        // 4. No engine at that path.
        match run(&request(&cli(&dir.join("no-such-lembas"))), &always) {
            Outcome::NotStarted(why) => assert!(why.contains("no-such-lembas"), "{}", why),
            other => panic!("expected NotStarted, got {:?}", other),
        }

        // 5. An engine that does not answer is stopped: when its time is
        //    over, and at once when the line is no longer wanted.
        let slow = stand_in("lembas-slow", "cat > /dev/null\nexec sleep 30");
        let mut req = request(&cli(&slow));
        req.timeout_ms = TIMEOUT_MS_MIN;
        let started = Instant::now();
        assert_eq!(
            run(&req, &always),
            Outcome::TimedOut(TIMEOUT_MS_MIN + GRACE_MS)
        );
        assert!(started.elapsed() < Duration::from_secs(10));
        let started = Instant::now();
        let asked = std::cell::Cell::new(0);
        let twice = || {
            asked.set(asked.get() + 1);
            asked.get() < 3
        };
        assert_eq!(run(&req, &twice), Outcome::Cancelled);
        assert!(started.elapsed() < Duration::from_secs(2));

        // 7. An engine asked to say its decisions: they are kept apart from
        //    its sentence.
        let talking = stand_in(
            "lembas-talks",
            "cat > /dev/null\necho 'lembas complete: debug: shell bash, cwd /x, timeout 8000 ms' >&2\n\
             echo 'lembas complete: debug: not logged in, no request' >&2\n\
             echo 'lembas complete: not logged in' >&2\nexit 1",
        );
        let mut req = request(&cli(&talking));
        req.debug = true;
        let (outcome, decisions) = run_said(&req, &always);
        assert_eq!(
            outcome,
            Outcome::Failed("lembas complete: not logged in".to_string())
        );
        assert_eq!(decisions.len(), 2);
        assert_eq!(decisions[0], "shell bash, cwd /x, timeout 8000 ms");
        let mut log = Log::default();
        log.attempt(SystemTime::now(), "git che", 30, outcome);
        log.decisions(decisions);
        let status = log.status(SystemTime::now(), "/x/lembas", "", 0);
        assert!(
            status.contains("  shell bash, cwd /x, timeout 8000 ms"),
            "{}",
            status
        );

        // 6. What a model says is text: one plain line of it is offered.
        let hostile = stand_in(
            "lembas-hostile",
            "cat > /dev/null\nprintf 'ckout \\033[31mmain\\nrm -rf /\\n'",
        );
        assert_eq!(
            run(&request(&cli(&hostile)), &always),
            Outcome::Suggestion("ckout [31mmain".to_string())
        );

        let _ = std::fs::remove_dir_all(&dir);
    }
}
