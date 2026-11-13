//! Test helpers for raven-tui (dev-only; never linked into the binary).
//!
//! - [`TempData`]: a fresh data dir per test. Nothing in the kit starts the app without one.
//! - [`screen`]: text and style dumps of a ratatui buffer, for snapshots.
//! - [`pty`]: the built binary in a pseudo-terminal, its screen read back through a terminal
//!   emulator.
//!
//! The fake API joins in phase 3 with the first code that sends a request.

pub mod pty;
pub mod screen;

use std::path::{Path, PathBuf};

/// A fresh, empty data dir that is removed when dropped.
pub struct TempData {
    dir: tempfile::TempDir,
}

impl TempData {
    #[allow(clippy::new_without_default)]
    pub fn new() -> Self {
        let dir =
            tempfile::Builder::new().prefix("raven-tui-test-").tempdir().expect("a temp dir can be created");
        Self { dir }
    }

    pub fn path(&self) -> &Path {
        self.dir.path()
    }

    pub fn db_path(&self) -> PathBuf {
        self.dir.path().join("twozero.db")
    }
}
