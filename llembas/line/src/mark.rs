//! The input mark: whether anything stands on the input line of a pane's
//! prompt, written by the terminal for LLeMbas, which places a command only
//! at an empty prompt (the engine's specification, *A command placed at the
//! prompt*).
//!
//! A small file beside the pane's status record, the person's alone, written
//! whole:
//!
//! ```text
//! llembas-term-input=1
//! id=<the status record's id>
//! seq=<the status record's seq>
//! typed=0 | 1
//! ```
//!
//! It counts only while `id` and `seq` are those of the pane's status record
//! and that record is at a prompt, so a mark that was not kept up says
//! nothing rather than something wrong.

use std::io::Write;
use std::path::{Path, PathBuf};

pub const MAGIC: &str = "llembas-term-input=1";

/// The mark's file for a pane, in the directory of the status records.
pub fn path(dir: &Path, pane: usize) -> PathBuf {
    dir.join(format!("pane-{}.input", pane))
}

/// Is this the id of a status record? 1 to 64 letters, digits, `.`, `_`,
/// `:` or `-`. Anything else is never written into a file.
pub fn valid_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 64
        && id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | ':' | '-'))
}

/// The mark as it is written; `None` for an id that is none.
pub fn text(id: &str, seq: u64, typed: bool) -> Option<String> {
    if !valid_id(id) {
        return None;
    }
    Some(format!(
        "{}\nid={}\nseq={}\ntyped={}\n",
        MAGIC,
        id,
        seq,
        if typed { 1 } else { 0 }
    ))
}

/// Write the mark of a pane: beside the file, closed to everybody else, then
/// moved over it, so that a reader sees the old mark or the new one.
pub fn write(dir: &Path, pane: usize, id: &str, seq: u64, typed: bool) -> std::io::Result<()> {
    let text = text(id, seq, typed).ok_or_else(|| {
        std::io::Error::new(std::io::ErrorKind::InvalidInput, "not a status record's id")
    })?;
    let path = path(dir, pane);
    let tmp = dir.join(format!("pane-{}.input.{}", pane, std::process::id()));
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let written = options
        .open(&tmp)
        .and_then(|mut file| file.write_all(text.as_bytes()))
        .and_then(|_| std::fs::rename(&tmp, &path));
    if written.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    written
}

/// Take a pane's mark away. That there is none is no error.
pub fn remove(dir: &Path, pane: usize) -> std::io::Result<()> {
    match std::fs::remove_file(path(dir, pane)) {
        Err(err) if err.kind() != std::io::ErrorKind::NotFound => Err(err),
        _ => Ok(()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_mark_as_written() {
        assert_eq!(
            text("4242.1700000000", 17, false).unwrap(),
            "llembas-term-input=1\nid=4242.1700000000\nseq=17\ntyped=0\n"
        );
        assert!(text("4242.1700000000", 18, true)
            .unwrap()
            .ends_with("seq=18\ntyped=1\n"));
        assert_eq!(text("", 1, false), None);
        assert_eq!(text("a\nseq=9", 1, false), None, "one fact a line");
        assert_eq!(text("a b", 1, false), None);
        assert!(valid_id("host-1:2_3.4"));
        assert!(!valid_id(&"x".repeat(65)));
        assert_eq!(
            path(Path::new("/run/t/status-1"), 12),
            PathBuf::from("/run/t/status-1/pane-12.input")
        );
    }

    #[test]
    fn the_mark_in_its_file() {
        let dir = std::env::temp_dir().join(format!(
            "llembas-line-mark-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0)
        ));
        std::fs::create_dir_all(&dir).unwrap();
        write(&dir, 3, "77.5", 4, true).unwrap();
        let file = path(&dir, 3);
        assert_eq!(
            std::fs::read_to_string(&file).unwrap(),
            "llembas-term-input=1\nid=77.5\nseq=4\ntyped=1\n"
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(&file).unwrap().permissions().mode();
            assert_eq!(mode & 0o777, 0o600, "the person's alone");
        }
        // written whole again, and nothing is left beside it
        write(&dir, 3, "77.5", 5, false).unwrap();
        assert!(std::fs::read_to_string(&file)
            .unwrap()
            .ends_with("seq=5\ntyped=0\n"));
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 1);
        assert!(write(&dir, 3, "not an id", 5, false).is_err());
        remove(&dir, 3).unwrap();
        assert!(!file.exists());
        remove(&dir, 3).unwrap();
        // a directory that is not there: an error, and nothing is made
        assert!(write(&dir.join("gone"), 1, "a", 1, false).is_err());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
