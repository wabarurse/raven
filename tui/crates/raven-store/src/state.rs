//! `state.json`: what raven remembers by itself (v2 plan §4) — where each note was left, the
//! graphics probe per terminal, the hnotes cache stamp, and until the page shell lands (V3) the
//! tabs and the explorer. The same `twozero.*` key names the desktop keeps in localStorage
//! (S16). What the owner sets lives in `settings.toml` (`settings.rs`), never here; no secret
//! is ever kept here.

use std::path::{Path, PathBuf};

use serde_json::{Map, Value};

use crate::{Result, StoreError, io_error};

/// The settings keys this build reads or writes. Later phases add theirs here.
pub mod keys {
    /// `updated` (default), `created` or `title`.
    pub const NOTES_SORT: &str = "twozero.notes.sort";
    /// Each note's view mode (W6): `{ "<note id>": "live" | "source" | "read" }`.
    pub const NOTES_MODES: &str = "twozero.notes.modes";
    /// The server the v1 app saved (`config.ts` `SERVER_KEY`). Read only by the migration, which
    /// moves it to `server_url` in settings.toml.
    pub const SERVER: &str = "twozero.server";
    /// The open tabs and their history (W1, W3): the desktop's `notes.workspace` blob.
    pub const NOTES_WORKSPACE: &str = "twozero.notes.workspace";
    /// The explorer's width (S9). The desktop keeps pixels (220–480); see `shell::layout`.
    pub const NOTES_FILES_WIDTH: &str = "twozero.notes.filesWidth";
    /// Where each note was left (W10): `{ "<note id>": { anchor, head, scrollTop } }`.
    pub const NOTES_POSITIONS: &str = "twozero.notes.positions";
    /// The graph's settings (G9–G13): the desktop's `GraphSettings` blob.
    pub const GRAPH_SETTINGS: &str = "twozero.graph.settings";
    /// The saved graph views (G14): `[{ id, name, settings }]`.
    pub const SAVED_GRAPHS: &str = "twozero.saved-graphs";
    /// The notes list's folded date groups (raven-tui): `["today", "month:2026-10", …]`.
    pub const LIST_FOLDS: &str = "twozero.tui.listFolds";
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct State {
    path: PathBuf,
    values: Map<String, Value>,
}

impl State {
    /// Reads the file. A missing file is an empty set; a file that is not a JSON object is an
    /// error rather than something to overwrite.
    pub fn load(path: &Path) -> Result<Self> {
        let values = match std::fs::read_to_string(path) {
            Ok(text) if text.trim().is_empty() => Map::new(),
            Ok(text) => serde_json::from_str::<Map<String, Value>>(&text)
                .map_err(|source| StoreError::Json { path: path.to_path_buf(), source })?,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Map::new(),
            Err(error) => return Err(io_error(path)(error)),
        };
        Ok(Self { path: path.to_path_buf(), values })
    }

    /// State that lives only in memory (tests, or a file that could not be read).
    pub fn in_memory() -> Self {
        Self::default()
    }

    pub fn get(&self, key: &str) -> Option<&Value> {
        self.values.get(key)
    }

    pub fn get_str(&self, key: &str) -> Option<&str> {
        self.values.get(key).and_then(Value::as_str)
    }

    /// Takes what is in the file now (another raven-tui on this data dir may have written
    /// since), so the next save changes only the key this app sets. A file that cannot be read
    /// leaves what this app has.
    pub fn refresh(&mut self) {
        if self.path.as_os_str().is_empty() {
            return;
        }
        if let Ok(fresh) = Self::load(&self.path) {
            self.values = fresh.values;
        }
    }

    /// Sets a key. Returns whether the stored value changed.
    pub fn set(&mut self, key: &str, value: Value) -> bool {
        if self.values.get(key) == Some(&value) {
            return false;
        }
        self.values.insert(key.to_owned(), value);
        true
    }

    pub fn remove(&mut self, key: &str) -> bool {
        self.values.remove(key).is_some()
    }

    /// Every key and value, in file order.
    pub fn values(&self) -> &Map<String, Value> {
        &self.values
    }

    /// The same values, kept at another path from now on (the migration's staging dir).
    pub fn moved_to(mut self, path: &Path) -> Self {
        self.path = path.to_path_buf();
        self
    }

    /// Writes the file owner-only (0600) through a temporary sibling and a rename, so a crash
    /// mid-write leaves the previous file intact.
    pub fn save(&self) -> Result<()> {
        if self.path.as_os_str().is_empty() {
            return Ok(());
        }
        let text = serde_json::to_string_pretty(&self.values).expect("a JSON map always serialises");
        crate::fsx::write_owner_only(&self.path, format!("{text}\n").as_bytes())
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn a_missing_file_is_empty_and_values_round_trip() {
        let dir = tempfile::tempdir().expect("temp dir");
        let path = dir.path().join("state.json");
        let mut state = State::load(&path).expect("loads");
        assert_eq!(state.get(keys::NOTES_SORT), None);

        assert!(state.set(keys::NOTES_SORT, json!("title")));
        assert!(!state.set(keys::NOTES_SORT, json!("title")), "an unchanged value is not a change");
        assert!(state.set("twozero.notes.workspace", json!({ "tabs": ["a"], "active": "a" })));
        state.save().expect("saves");

        let reloaded = State::load(&path).expect("reloads");
        assert_eq!(reloaded.get_str(keys::NOTES_SORT), Some("title"));
        assert_eq!(reloaded.get("twozero.notes.workspace"), Some(&json!({ "tabs": ["a"], "active": "a" })));
        assert_eq!(reloaded, state);
        assert!(!dir.path().join("state.json.tmp").exists());
        assert_eq!(crate::fsx::mode(&path), Some(0o600), "owner only");
    }

    #[test]
    fn a_broken_file_is_reported_not_overwritten() {
        let dir = tempfile::tempdir().expect("temp dir");
        let path = dir.path().join("state.json");
        std::fs::write(&path, "{ not json").expect("writes");
        let error = State::load(&path).expect_err("refused");
        assert!(error.to_string().contains("state.json is not valid JSON"), "{error}");
        assert_eq!(std::fs::read_to_string(&path).expect("reads"), "{ not json");
    }
}
