//! The terminal's own history of commands: the lines it saw run in its panes,
//! kept for the suggestions it draws after the cursor. It is not the shell's
//! history file, and never reads one.
//!
//! What is kept of a command: its text, how it ended, the directory it ran in
//! and when. What is never kept: a line that starts with a space (the shells'
//! own way of saying "do not remember this"), a line of several lines, a
//! command that was not found, anything with a control character in it, and
//! a line that looks as if it holds a secret ([`crate::secret`]): what is not
//! kept is never offered back and never goes anywhere later. A pane marked
//! private records nothing, which is the caller's to see to.
//!
//! The file is the person's alone (mode 0600), one command a line, appended
//! to as commands run and rewritten smaller when it has grown.

use std::io::Write;
use std::path::Path;

/// The first line of the file.
pub const HEADER: &str = "# llembas-term history 1";
/// The most bytes of one command that are kept.
pub const MAX_COMMAND_BYTES: usize = 2000;
/// An exit status that is not known.
pub const NO_EXIT: i32 = -1;
/// The shells' exit status for a command that does not exist.
const NOT_FOUND: i32 = 127;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub command: String,
    /// Its exit status, or [`NO_EXIT`].
    pub exit: i32,
    /// The directory it ran in; empty when not known.
    pub cwd: String,
    /// When it ended, seconds since the epoch.
    pub time: u64,
}

/// Is this a command the history keeps?
pub fn accepts(command: &str, exit: i32) -> bool {
    if command.starts_with(' ') || exit == NOT_FOUND {
        return false;
    }
    let trimmed = command.trim();
    !trimmed.is_empty()
        && trimmed.len() <= MAX_COMMAND_BYTES
        && trimmed.chars().all(crate::suggest::is_shown)
        && !crate::secret::looks_secret(trimmed)
}

fn escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '\\' => out.push_str("\\\\"),
            '\t' => out.push_str("\\t"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            c => out.push(c),
        }
    }
    out
}

fn unescape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut chars = text.chars();
    while let Some(c) = chars.next() {
        if c != '\\' {
            out.push(c);
            continue;
        }
        match chars.next() {
            Some('t') => out.push('\t'),
            Some('n') => out.push('\n'),
            Some('r') => out.push('\r'),
            Some(other) => out.push(other),
            None => out.push('\\'),
        }
    }
    out
}

impl Entry {
    /// The entry as one line of the file, without the line break.
    pub fn to_line(&self) -> String {
        format!(
            "{}\t{}\t{}\t{}",
            self.time,
            self.exit,
            escape(&self.cwd),
            escape(&self.command)
        )
    }

    /// An entry from a line of the file; `None` for a line that is not one.
    pub fn from_line(line: &str) -> Option<Entry> {
        let mut parts = line.splitn(4, '\t');
        let time = parts.next()?.parse::<u64>().ok()?;
        let exit = parts.next()?.parse::<i32>().ok()?;
        let cwd = unescape(parts.next()?);
        let command = unescape(parts.next()?);
        if !accepts(&command, exit) {
            return None;
        }
        Some(Entry {
            command,
            exit,
            cwd,
            time,
        })
    }
}

#[derive(Debug, Clone, Default)]
pub struct History {
    /// The oldest first; each command once.
    entries: Vec<Entry>,
    max: usize,
}

impl History {
    pub fn new(max: usize) -> Self {
        History {
            entries: Vec::new(),
            max,
        }
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    pub fn entries(&self) -> &[Entry] {
        &self.entries
    }

    pub fn clear(&mut self) {
        self.entries.clear();
    }

    /// Keep a command. A command that is there already moves to the newest
    /// place; the oldest go when there are more than `max`. Returns whether it
    /// was kept.
    pub fn add(&mut self, entry: Entry) -> bool {
        if self.max == 0 || !accepts(&entry.command, entry.exit) {
            return false;
        }
        let mut entry = entry;
        entry.command = entry.command.trim().to_string();
        self.entries.retain(|e| e.command != entry.command);
        self.entries.push(entry);
        if self.entries.len() > self.max {
            let extra = self.entries.len() - self.max;
            self.entries.drain(0..extra);
        }
        true
    }

    /// The rest of the newest command that starts with what is typed; `None`
    /// when there is none, or nothing is typed.
    pub fn suggest(&self, typed: &str) -> Option<&str> {
        if typed.is_empty() || typed.starts_with(' ') {
            return None;
        }
        for entry in self.entries.iter().rev() {
            if entry.command.len() > typed.len() && entry.command.starts_with(typed) {
                return Some(&entry.command[typed.len()..]);
            }
        }
        None
    }

    /// Read a history from the text of its file. Lines that are not entries
    /// are passed over. Returns the history and how many lines the text had.
    pub fn parse(text: &str, max: usize) -> (History, usize) {
        let mut history = History::new(max);
        let mut lines = 0;
        for line in text.lines() {
            lines += 1;
            if line.starts_with('#') {
                continue;
            }
            if let Some(entry) = Entry::from_line(line) {
                history.add(entry);
            }
        }
        (history, lines)
    }

    /// The whole history as the text of its file.
    pub fn serialize(&self) -> String {
        let mut out = String::from(HEADER);
        out.push('\n');
        for entry in &self.entries {
            out.push_str(&entry.to_line());
            out.push('\n');
        }
        out
    }
}

#[cfg(unix)]
fn private_options() -> std::fs::OpenOptions {
    use std::os::unix::fs::OpenOptionsExt;
    let mut options = std::fs::OpenOptions::new();
    options.mode(0o600);
    options
}

#[cfg(not(unix))]
fn private_options() -> std::fs::OpenOptions {
    std::fs::OpenOptions::new()
}

/// Read the history file. A file that is not there is an empty history. When
/// the file has grown to more than twice what is kept, it is rewritten; and
/// so it is when it holds a line that is not kept (one that looks as if it
/// holds a secret, written before that was looked for): such a line does not
/// stay on disk.
pub fn load(path: &Path, max: usize) -> std::io::Result<History> {
    let text = match std::fs::read_to_string(path) {
        Ok(text) => text,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(History::new(max)),
        Err(err) => return Err(err),
    };
    let (history, lines) = History::parse(&text, max);
    // a line that is no entry: among them one `from_line` does not keep
    let unkept = text
        .lines()
        .any(|line| !line.is_empty() && !line.starts_with('#') && Entry::from_line(line).is_none());
    if unkept || lines > max.saturating_mul(2) + 16 {
        save(path, &history)?;
    }
    Ok(history)
}

/// Write the whole history: to a file beside it that is the person's alone,
/// then moved over it.
pub fn save(path: &Path, history: &History) -> std::io::Result<()> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let mut tmp = path.as_os_str().to_owned();
    tmp.push(format!(".{}.tmp", std::process::id()));
    let tmp = std::path::PathBuf::from(tmp);
    let _ = std::fs::remove_file(&tmp);
    let result = (|| {
        let mut file = private_options().write(true).create_new(true).open(&tmp)?;
        file.write_all(history.serialize().as_bytes())?;
        file.sync_all()?;
        std::fs::rename(&tmp, path)
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    result
}

/// Add one command to the end of the file, making the file (the person's
/// alone) when it is not there.
pub fn append(path: &Path, entry: &Entry) -> std::io::Result<()> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let mut file = private_options().append(true).create(true).open(path)?;
    let mut text = String::new();
    if file.metadata()?.len() == 0 {
        text.push_str(HEADER);
        text.push('\n');
    }
    text.push_str(&entry.to_line());
    text.push('\n');
    file.write_all(text.as_bytes())
}

/// Forget everything: the file is removed.
pub fn remove(path: &Path) -> std::io::Result<()> {
    match std::fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(err) => Err(err),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    fn entry(command: &str, exit: i32) -> Entry {
        Entry {
            command: command.to_string(),
            exit,
            cwd: "/home/user/project".to_string(),
            time: 1700000000,
        }
    }

    /// A directory of its own for one test.
    fn scratch(name: &str) -> std::path::PathBuf {
        static N: AtomicUsize = AtomicUsize::new(0);
        let dir = std::env::temp_dir().join(format!(
            "llembas-line-test-{}-{}-{}",
            std::process::id(),
            N.fetch_add(1, Ordering::SeqCst),
            name
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn what_is_kept_and_what_is_not() {
        assert!(accepts("git status", 0));
        assert!(
            accepts("make test", 2),
            "a command that failed is still one"
        );
        assert!(accepts("ls", NO_EXIT));
        assert!(
            !accepts(" export TOKEN=secret", 0),
            "a line that starts with a space"
        );
        assert!(!accepts("gti status", 127), "a command that was not found");
        assert!(!accepts("", 0));
        assert!(!accepts("   ", 0));
        assert!(
            !accepts("ls \u{202E}txt.exe", 0) && !accepts("ls\u{200B} -la", 0),
            "nothing that is drawn as nothing: a suggestion is what was seen"
        );
        assert!(!accepts("echo a\necho b", 0), "several lines");
        assert!(!accepts("echo \u{1b}[31m", 0), "a control character");
        let long: String = std::iter::repeat('a').take(MAX_COMMAND_BYTES + 1).collect();
        assert!(!accepts(&long, 0));
        // a line that looks as if it holds a secret
        assert!(!accepts("export GITHUB_TOKEN=abc123", 0));
        assert!(!accepts("mysql -u root -pS3cretWord shop", 0));
        assert!(!accepts("curl -u alice:hunter2 https://example.org", 1));
        assert!(accepts("export GITHUB_TOKEN=$(gh auth token)", 0));
        assert!(accepts("mysql -u root -p shop", 0));
    }

    #[test]
    fn a_secret_is_neither_kept_nor_left_in_the_file() {
        let mut h = History::new(10);
        assert!(h.add(entry("git status", 0)));
        assert!(!h.add(entry("export GITHUB_TOKEN=abc123", 0)));
        assert_eq!(h.len(), 1);
        assert_eq!(h.suggest("export"), None, "never offered back");

        // a file from before this was looked for
        let dir = scratch("secret");
        let path = dir.join("history");
        let old = format!(
            "{}\n{}\n{}\n{}\n",
            HEADER,
            entry("git status", 0).to_line(),
            entry("export GITHUB_TOKEN=abc123", 0).to_line(),
            entry("ls -la", 0).to_line()
        );
        std::fs::write(&path, old).unwrap();
        let h = load(&path, 100).unwrap();
        assert_eq!(h.len(), 2, "read without it");
        assert_eq!(h.suggest("export"), None);
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(!text.contains("abc123"), "and it is gone from the disk");
        assert!(text.contains("git status") && text.contains("ls -la"));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn adding() {
        let mut h = History::new(3);
        assert!(h.add(entry("one", 0)));
        assert!(h.add(entry("two  ", 0)));
        assert!(!h.add(entry(" secret", 0)));
        assert!(h.add(entry("one", 1)));
        let commands: Vec<&str> = h.entries().iter().map(|e| e.command.as_str()).collect();
        assert_eq!(
            commands,
            vec!["two", "one"],
            "each once, the newest last, trimmed"
        );
        assert_eq!(h.entries()[1].exit, 1, "and as it last ended");
        h.add(entry("three", 0));
        h.add(entry("four", 0));
        assert_eq!(h.len(), 3);
        assert_eq!(h.entries()[0].command, "one", "the oldest went");
        let mut none = History::new(0);
        assert!(
            !none.add(entry("x", 0)),
            "a history of nothing keeps nothing"
        );
        assert!(none.is_empty());
    }

    #[test]
    fn suggesting() {
        let mut h = History::new(10);
        h.add(entry("git status", 0));
        h.add(entry("git stash pop", 0));
        h.add(entry("ls -la", 0));
        assert_eq!(
            h.suggest("git st"),
            Some("ash pop"),
            "the newest that starts so"
        );
        assert_eq!(h.suggest("git stat"), Some("us"));
        assert_eq!(h.suggest("git status"), None, "nothing left to offer");
        assert_eq!(h.suggest("l"), Some("s -la"));
        assert_eq!(h.suggest(""), None, "nothing typed");
        assert_eq!(
            h.suggest(" git"),
            None,
            "a line that asks not to be remembered"
        );
        assert_eq!(h.suggest("cargo"), None);
        assert_eq!(h.suggest("Git"), None, "as typed, not folded");
        h.clear();
        assert_eq!(h.suggest("git"), None);
    }

    #[test]
    fn the_file_text() {
        let mut h = History::new(10);
        h.add(Entry {
            command: "echo a\\tb".to_string(),
            exit: 0,
            cwd: "/tmp/with\ttab".to_string(),
            time: 5,
        });
        h.add(entry("ls", 2));
        let text = h.serialize();
        assert_eq!(
            text,
            "# llembas-term history 1\n5\t0\t/tmp/with\\ttab\techo a\\\\tb\n1700000000\t2\t/home/user/project\tls\n"
        );
        let (back, lines) = History::parse(&text, 10);
        assert_eq!(lines, 3);
        assert_eq!(back.entries(), h.entries());
        // lines that are not entries are passed over, never an error
        let (odd, _) = History::parse(
            "nonsense\n1\t0\n\nx\t0\t/\tls\n7\t0\t/\t secret\n8\t127\t/\tgti\n9\t0\t/\tok\n",
            10,
        );
        assert_eq!(odd.len(), 1);
        assert_eq!(odd.entries()[0].command, "ok");
        // only the newest are kept
        let (few, _) = History::parse("1\t0\t/\ta\n2\t0\t/\tb\n3\t0\t/\tc\n", 2);
        assert_eq!(few.entries()[0].command, "b");
    }

    #[test]
    fn the_file_itself() {
        let dir = scratch("file");
        let path = dir.join("sub").join("history");
        assert!(
            load(&path, 10).unwrap().is_empty(),
            "no file: an empty history"
        );
        append(&path, &entry("git status", 0)).unwrap();
        append(&path, &entry("ls", 0)).unwrap();
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.starts_with("# llembas-term history 1\n"));
        assert_eq!(text.lines().count(), 3);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(&path).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode, 0o600, "the person's alone");
        }
        let h = load(&path, 10).unwrap();
        assert_eq!(h.len(), 2);
        assert_eq!(h.suggest("git"), Some(" status"));
        remove(&path).unwrap();
        remove(&path).unwrap();
        assert!(load(&path, 10).unwrap().is_empty());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_file_that_grew_is_rewritten_smaller() {
        let dir = scratch("grow");
        let path = dir.join("history");
        for i in 0..40 {
            append(&path, &entry(&format!("command {}", i % 5), 0)).unwrap();
        }
        assert_eq!(std::fs::read_to_string(&path).unwrap().lines().count(), 41);
        let h = load(&path, 3).unwrap();
        assert_eq!(h.len(), 3);
        let text = std::fs::read_to_string(&path).unwrap();
        assert_eq!(text.lines().count(), 4, "the header and the three kept");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(&path).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode, 0o600, "still the person's alone");
        }
        let files: Vec<_> = std::fs::read_dir(&dir).unwrap().collect();
        assert_eq!(files.len(), 1, "nothing left beside it");
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
