//! Test helpers for raven-tui (dev-only; never linked into the binary).
//!
//! - [`TempData`]: a fresh data dir per test. Nothing in the kit starts the app without one.
//! - [`screen`]: text and style dumps of a ratatui buffer, for snapshots.
//! - [`pty`]: the built binary in a pseudo-terminal, its screen read back through a terminal
//!   emulator.
//! - [`fake_api`]: a loopback HTTP server that answers like the Go API (sync model, bearer
//!   token, recorded calls).
//! - [`fake_remote`]: the fake API's handwritten notes and links (phase 9).
//! - [`legacy`]: a v1 data dir (database with an unflushed `-wal`, blobs, settings, token,
//!   dev files) for the move into `~/.raven`.
//! - [`graphics`]: pictures decoded back out of kitty / iTerm2 / sixel escapes (v2 V6).
//! - [`pages`]: handwritten page pictures with real strokes (thin ink on ruled paper).
//! - [`fake_openai`]: a loopback HTTP server that answers like OpenAI's Responses API (model
//!   check, streamed completions, scripted failures, recorded calls) — what every test that
//!   refines talks to.
//! - [`dev_stack`]: the real API on loopback and a second device on the TypeScript engine,
//!   for `npm run test:tui:sync` only.

pub mod dev_stack;
pub mod fake_api;
pub mod fake_openai;
pub mod fake_remote;
pub mod graphics;
pub mod legacy;
pub mod pages;
pub mod pty;
pub mod screen;
pub mod term;

use std::path::{Path, PathBuf};

pub use fake_api::FakeApi;
pub use fake_openai::FakeOpenAi;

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
        self.dir.path().join("raven.db")
    }
}
