//! What is carried over from the terminal's earlier name. LLeMbas TERM was
//! called LLeMbas TTY up to 1.0.0-beta.5, and kept its files in directories
//! of that name (`llembas-tty`).
//!
//! Once, at the first start under the new name: when the terminal's own data
//! directory does not exist yet and the one of the old name beside it does,
//! the new one is made and the files the terminal itself keeps are copied
//! into it. Nothing of the old directory is moved, changed or removed, and
//! nothing that exists in the new place is ever written over: a directory
//! that is already there is left exactly as it is.
//!
//! The person's own configuration file is not copied: the terminal reads the
//! one of the old name where it is, for as long as there is none of the new
//! name (`config`, where the file is looked for), and says so.

use std::io::Write;
use std::path::{Path, PathBuf};

/// The directory name the terminal used before it was renamed.
pub const OLD_NAME: &str = "llembas-tty";

/// The files of the data directory that are carried over: the terminal's own
/// history of commands, and the mark that the person has chosen settings
/// through the terminal before.
pub const CARRIED: [&str; 2] = ["command-history", "settings-chosen"];

/// The directory of the old name beside `new`.
pub fn old_dir(new: &Path) -> Option<PathBuf> {
    let parent = new.parent()?;
    new.file_name()?;
    Some(parent.join(OLD_NAME))
}

#[cfg(unix)]
fn make_dir(path: &Path) -> std::io::Result<()> {
    use std::os::unix::fs::DirBuilderExt;
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    std::fs::DirBuilder::new().mode(0o700).create(path)
}

#[cfg(not(unix))]
fn make_dir(path: &Path) -> std::io::Result<()> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    std::fs::DirBuilder::new().create(path)
}

#[cfg(unix)]
fn new_private_file(path: &Path) -> std::io::Result<std::fs::File> {
    use std::os::unix::fs::OpenOptionsExt;
    std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)
}

#[cfg(not(unix))]
fn new_private_file(path: &Path) -> std::io::Result<std::fs::File> {
    std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
}

/// Carry the terminal's own files over into its data directory `new`, when
/// that does not exist and the directory of the old name beside it does.
/// Returns the names of the files that were copied: empty when there was
/// nothing to do (the usual case, and every start after the first).
pub fn data_dir(new: &Path) -> std::io::Result<Vec<String>> {
    // anything at all in the new place, a dangling link too, and it is left alone
    if std::fs::symlink_metadata(new).is_ok() {
        return Ok(Vec::new());
    }
    let old = match old_dir(new) {
        Some(old) => old,
        None => return Ok(Vec::new()),
    };
    match std::fs::symlink_metadata(&old) {
        Ok(meta) if meta.is_dir() => {}
        _ => return Ok(Vec::new()),
    }
    make_dir(new)?;
    let mut carried = Vec::new();
    for name in CARRIED {
        let from = old.join(name);
        // a plain file of the person's own; never what a link points at
        match std::fs::symlink_metadata(&from) {
            Ok(meta) if meta.is_file() => {}
            _ => continue,
        }
        let bytes = std::fs::read(&from)?;
        let mut file = new_private_file(&new.join(name))?;
        file.write_all(&bytes)?;
        carried.push(name.to_string());
    }
    Ok(carried)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    fn scratch(name: &str) -> PathBuf {
        static N: AtomicUsize = AtomicUsize::new(0);
        let dir = std::env::temp_dir().join(format!(
            "llembas-line-migrate-{}-{}-{}",
            std::process::id(),
            name,
            N.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn carried_once_and_the_old_ones_stay() {
        let base = scratch("once");
        let old = base.join(OLD_NAME);
        let new = base.join("llembas-term");
        std::fs::create_dir_all(&old).unwrap();
        let history = "# llembas-tty history 1\n1700000000\t0\t/home/user\tls\n";
        std::fs::write(old.join("command-history"), history).unwrap();
        std::fs::write(old.join("settings-chosen"), "").unwrap();
        std::fs::write(old.join("recent-commands.json"), "[]").unwrap();

        let carried = data_dir(&new).unwrap();
        assert_eq!(carried, vec!["command-history", "settings-chosen"]);
        assert_eq!(
            std::fs::read_to_string(new.join("command-history")).unwrap(),
            history
        );
        assert!(new.join("settings-chosen").is_file());
        assert!(
            !new.join("recent-commands.json").exists(),
            "only the terminal's own two files"
        );
        // the old ones are where they were, as they were
        assert_eq!(
            std::fs::read_to_string(old.join("command-history")).unwrap(),
            history
        );
        assert!(old.join("settings-chosen").is_file());
        assert!(old.join("recent-commands.json").is_file());
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = |p: &Path| std::fs::metadata(p).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode(&new), 0o700, "the person's alone");
            assert_eq!(mode(&new.join("command-history")), 0o600);
        }
        // the history of the old name is read as it is
        let (h, _) = crate::history::History::parse(
            &std::fs::read_to_string(new.join("command-history")).unwrap(),
            10,
        );
        assert_eq!(h.entries()[0].command, "ls");

        // a second start: the new directory is there, nothing is done
        std::fs::write(new.join("command-history"), "changed since\n").unwrap();
        assert!(data_dir(&new).unwrap().is_empty());
        assert_eq!(
            std::fs::read_to_string(new.join("command-history")).unwrap(),
            "changed since\n"
        );
    }

    #[test]
    fn nothing_is_written_over() {
        let base = scratch("exists");
        let old = base.join(OLD_NAME);
        let new = base.join("llembas-term");
        std::fs::create_dir_all(&old).unwrap();
        std::fs::create_dir_all(&new).unwrap();
        std::fs::write(old.join("command-history"), "old\n").unwrap();
        assert!(data_dir(&new).unwrap().is_empty());
        assert!(
            !new.join("command-history").exists(),
            "a directory that exists is left exactly as it is"
        );
    }

    #[test]
    fn nothing_to_carry() {
        let base = scratch("none");
        let new = base.join("llembas-term");
        assert!(data_dir(&new).unwrap().is_empty());
        assert!(!new.exists(), "no old directory: none is made");

        // an old directory with neither file: the new one is made, empty
        std::fs::create_dir_all(base.join(OLD_NAME)).unwrap();
        assert!(data_dir(&new).unwrap().is_empty());
        assert!(new.is_dir());
    }

    #[cfg(unix)]
    #[test]
    fn a_link_is_not_followed() {
        let base = scratch("link");
        let old = base.join(OLD_NAME);
        let new = base.join("llembas-term");
        std::fs::create_dir_all(&old).unwrap();
        std::fs::write(base.join("elsewhere"), "not the terminal's\n").unwrap();
        std::os::unix::fs::symlink(base.join("elsewhere"), old.join("command-history")).unwrap();
        assert!(data_dir(&new).unwrap().is_empty());
        assert!(!new.join("command-history").exists());
    }
}
