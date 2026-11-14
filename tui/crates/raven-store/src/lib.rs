//! The local store of raven-tui: its own data dir, its own SQLite file with the same schema the
//! TypeScript clients use (v1–v4), the note repo, the blob cache, `settings.json` and the token
//! file. Nothing here opens a socket.

pub mod blobs;
pub mod files;
pub mod paths;
pub mod repo;
pub mod schema;
pub mod settings;
pub mod sync_state;
pub mod token;

pub use blobs::BlobDir;
pub use files::FileAsset;
pub use paths::{DataDir, InstanceLock, RunEnv};
pub use repo::{NoteWrite, Store};
pub use settings::Settings;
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
}

pub type Result<T> = std::result::Result<T, StoreError>;

pub(crate) fn io_error(path: &std::path::Path) -> impl FnOnce(std::io::Error) -> StoreError + '_ {
    move |source| StoreError::Io { path: path.to_path_buf(), source }
}
