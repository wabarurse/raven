//! Persistent undo (v2 plan §1.3, vim's undofile): one file a note under `~/.raven/undo/`,
//! named by the note's id, written with autosave on the store thread. What is in a file is the
//! editor's business (`raven_core::editor::UndoHistory::to_file`); this module only keeps them.

use std::path::{Path, PathBuf};

use crate::{Result, fsx};

/// The file of note `id` in `dir`. An id is a UUID; anything else in it is dropped so a file
/// can never land outside the directory.
pub fn file(dir: &Path, id: &str) -> Option<PathBuf> {
    let name: String = id.chars().filter(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_').collect();
    (!name.is_empty()).then(|| dir.join(name))
}

/// Writes note `id`'s undo file (0600 in a 0700 dir); empty `bytes` removes it.
pub fn save(dir: &Path, id: &str, bytes: &[u8]) -> Result<()> {
    let Some(path) = file(dir, id) else { return Ok(()) };
    if bytes.is_empty() {
        remove(dir, id);
        return Ok(());
    }
    fsx::create_dir_owner_only(dir)?;
    fsx::write_owner_only(&path, bytes)
}

/// Note `id`'s undo file, if there is one.
pub fn load(dir: &Path, id: &str) -> Option<Vec<u8>> {
    std::fs::read(file(dir, id)?).ok()
}

/// The note is gone for good: so is its undo file.
pub fn remove(dir: &Path, id: &str) {
    if let Some(path) = file(dir, id) {
        let _ = std::fs::remove_file(path);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn files_round_trip_and_stay_in_their_dir() {
        let dir = std::env::temp_dir().join(format!("raven-undo-test-{}", std::process::id()));
        save(&dir, "abc-123", b"{}").expect("saved");
        assert_eq!(load(&dir, "abc-123").as_deref(), Some(&b"{}"[..]));
        assert_eq!(file(&dir, "../../etc/passwd"), Some(dir.join("etcpasswd")));
        #[cfg(unix)]
        assert_eq!(fsx::mode(&dir.join("abc-123")), Some(0o600));
        remove(&dir, "abc-123");
        assert_eq!(load(&dir, "abc-123"), None);
        save(&dir, "x", b"1").expect("saved");
        save(&dir, "x", b"").expect("emptied");
        assert_eq!(load(&dir, "x"), None);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
