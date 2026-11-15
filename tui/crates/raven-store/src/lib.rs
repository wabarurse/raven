//! The local store of raven-tui: `~/.raven` (v2 plan §4), its own SQLite file with the same
//! schema the TypeScript clients use (v1–v4), the note repo, the blob cache, `settings.toml`,
//! `state.json`, and the move from the v1 data dir. Nothing here opens a socket.

pub use rusqlite;

pub mod blobs;
pub mod files;
pub mod fsx;
pub mod migrate;
pub mod paths;
pub mod repo;
pub mod schema;
pub mod settings;
pub mod state;
pub mod sync_state;
pub mod token;

pub use blobs::BlobDir;
pub use files::FileAsset;
pub use paths::{DataDir, InstanceLock, RunEnv};
pub use repo::{NoteWrite, Store};
pub use settings::{Settings, SettingsFile};
pub use state::State;
pub use token::{ApiToken, FileTokenStore, Secret, TokenStore};

/// Everything that can go wrong in the store. Messages are shown to the user as they are.
#[derive(Debug, thiserror::Error)]
pub enum StoreError {
    #[error("database: {0}")]
    Sqlite(#[from] rusqlite::Error),
    #[error("{path}: {source}")]
    Io {
        path: std::path::PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error("{path} is not valid JSON: {source}")]
    Json {
        path: std::path::PathBuf,
        #[source]
        source: serde_json::Error,
    },
    #[error("no home directory to keep notes in; set RAVEN_USER_DATA_DIR")]
    NoDataDir,
    #[error(
        "this database was written by a newer raven (schema v{found}; this build knows v{known}). update raven-tui."
    )]
    NewerSchema { found: i64, known: i64 },
    #[error("another raven-tui is already running on {0} (one app a data dir; its lock is held)")]
    AlreadyRunning(std::path::PathBuf),
    #[error(
        "raven-tui is still running from the old folder ({0}); quit it, then start again to move the notes to ~/.raven"
    )]
    LegacyInUse(std::path::PathBuf),
    #[error(
        "the notes were not moved to ~/.raven yet: {0}. the old folder was not changed; the next start tries again (set RAVEN_USER_DATA_DIR to another folder to start without them meanwhile)."
    )]
    Migration(String),
    #[error(
        "the notes are in ~/.raven now, but the old folder was not renamed yet: {0}. nothing was lost; the next start finishes it."
    )]
    MigrationUnfinished(String),
}

pub type Result<T> = std::result::Result<T, StoreError>;

pub(crate) fn io_error(path: &std::path::Path) -> impl FnOnce(std::io::Error) -> StoreError + '_ {
    move |source| StoreError::Io { path: path.to_path_buf(), source }
}
