//! Locks between raven-tui instances on one data dir (owner 2026-11-16: "we can allow multiple
//! instances of the app to be opened but if a terminal is already editing note x, we only lock
//! that note saying its already opened somewhere").
//!
//! Any number of apps may run on `~/.raven`. What one of them must have alone is taken as an
//! advisory lock (`flock`) on a file under `locks/`:
//!
//! - `locks/note-<id>`: the note open in an editor. Taken when the editor page shows the note,
//!   dropped when it leaves it. Another app opens the note read-only meanwhile.
//! - `locks/sync`: the one app that talks to the server (the sync leader). Taken by whichever app
//!   asks first, kept until it exits; the others take it over then.
//!
//! The system releases an advisory lock when its process ends however it ends (quit, panic,
//! `kill -9`), so a crash never leaves a note stuck: the next try simply gets it. The files are
//! never removed (removing a lock file another process is about to lock would give two holders);
//! each holds the pid of its last holder, for people reading the directory.

use std::fs::{File, OpenOptions, TryLockError};
use std::io::{Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

/// A lock this process holds; dropped, it is released.
#[derive(Debug)]
pub struct FileLock {
    path: PathBuf,
    _file: File,
}

impl FileLock {
    pub fn path(&self) -> &Path {
        &self.path
    }
}

/// Takes the lock on `path` (created, with its directory, if missing). `Ok(None)`: another
/// process holds it.
pub fn try_lock(path: &Path) -> std::io::Result<Option<FileLock>> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let mut file = {
        let mut options = OpenOptions::new();
        options.create(true).truncate(false).read(true).write(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt as _;
            options.mode(0o600);
        }
        options.open(path)?
    };
    match file.try_lock() {
        Ok(()) => {
            // Whose it is, for a person looking (the lock itself is the flock).
            let _ = file.set_len(0);
            let _ = file.seek(SeekFrom::Start(0));
            let _ = writeln!(file, "{}", std::process::id());
            Ok(Some(FileLock { path: path.to_path_buf(), _file: file }))
        }
        Err(TryLockError::WouldBlock) => Ok(None),
        Err(TryLockError::Error(error)) => Err(error),
    }
}

/// Whether another process holds the lock on `path` (taken and dropped again to find out; an
/// error reading it counts as free, so a broken locks directory never makes notes read-only).
pub fn held_elsewhere(path: &Path) -> bool {
    matches!(try_lock(path), Ok(None))
}

/// The lock file of a note.
pub fn note_lock_path(locks_dir: &Path, id: &str) -> PathBuf {
    // Note ids are UUIDs; anything else is kept to safe characters.
    let safe: String =
        id.chars().map(|c| if c.is_ascii_alphanumeric() || c == '-' { c } else { '_' }).collect();
    locks_dir.join(format!("note-{safe}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_lock_is_one_holders_and_goes_with_it() {
        let dir = tempfile::tempdir().expect("temp dir");
        let path = note_lock_path(&dir.path().join("locks"), "n-1");
        let held = try_lock(&path).expect("locks").expect("free");
        // flock is per open file description: a second open in this process is another holder.
        assert!(try_lock(&path).expect("locks").is_none(), "held");
        assert!(held_elsewhere(&path));
        assert_eq!(std::fs::read_to_string(&path).expect("reads").trim(), std::process::id().to_string());
        drop(held);
        assert!(!held_elsewhere(&path));
        assert!(try_lock(&path).expect("locks").is_some(), "released");
        assert_eq!(note_lock_path(Path::new("/l"), "a/b").file_name().unwrap(), "note-a_b");
    }
}
