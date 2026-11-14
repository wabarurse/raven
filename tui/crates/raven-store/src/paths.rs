//! Where the terminal app keeps its files (plan §3). Its own directory — never the desktop's.
//!
//! ```text
//! twozero.db     (twozero-dev.db when IS_DEV=true)   notes, files, sync_state
//! blobs/         (blobs-dev)                          attachment bytes
//! settings.json  (settings-dev.json)                  the twozero.* keys, the saved server among them
//! api-token      (api-token-dev)       mode 0600      the server's RAVEN_API_TOKEN
//! anthropic-api-key (anthropic-api-key-dev) mode 0600   the key ✦ refine calls Claude with
//! ```
//!
//! A dev run (`make tui`) and a normal run share nothing: a server or a token saved in one is
//! never read by the other, so the dev database cannot be synced with the other's server.

use std::path::{Path, PathBuf};

use raven_core::ident::{APP_NAME, DATA_DIR_ID};

use crate::{Result, StoreError, io_error};

/// The run configuration read from the environment, with the desktop's variable names (S15).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct RunEnv {
    /// `RAVEN_USER_DATA_DIR`: overrides the platform data dir. Every test sets it.
    pub user_data_dir: Option<PathBuf>,
    /// `IS_DEV=true`: the dev database, blob dir, settings and token, and the local server.
    pub is_dev: bool,
}

impl RunEnv {
    pub fn from_process() -> Self {
        let var = |name: &str| std::env::var(name).ok().filter(|value| !value.is_empty());
        Self {
            user_data_dir: var("RAVEN_USER_DATA_DIR").map(PathBuf::from),
            is_dev: var("IS_DEV").as_deref() == Some("true"),
        }
    }
}

/// The resolved data dir and the file names inside it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DataDir {
    root: PathBuf,
    is_dev: bool,
}

impl DataDir {
    /// Resolves the directory without touching the disk.
    pub fn resolve(env: &RunEnv) -> Result<Self> {
        let root = match &env.user_data_dir {
            Some(dir) => dir.clone(),
            None => {
                let base = directories::BaseDirs::new().ok_or(StoreError::NoDataDir)?;
                base.data_dir().join(if cfg!(target_os = "macos") { DATA_DIR_ID } else { APP_NAME })
            }
        };
        Ok(Self { root, is_dev: env.is_dev })
    }

    /// Creates the directory (and the blob dir) if missing.
    pub fn create(&self) -> Result<()> {
        for dir in [self.root.clone(), self.blobs_dir()] {
            std::fs::create_dir_all(&dir).map_err(io_error(&dir))?;
        }
        Ok(())
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn is_dev(&self) -> bool {
        self.is_dev
    }

    pub fn db_path(&self) -> PathBuf {
        self.root.join(if self.is_dev { "twozero-dev.db" } else { "twozero.db" })
    }

    pub fn blobs_dir(&self) -> PathBuf {
        self.root.join(if self.is_dev { "blobs-dev" } else { "blobs" })
    }

    pub fn settings_path(&self) -> PathBuf {
        self.root.join(if self.is_dev { "settings-dev.json" } else { "settings.json" })
    }

    /// The owner-only file holding this device's API token (`token.rs`).
    pub fn api_token_path(&self) -> PathBuf {
        self.root.join(if self.is_dev { "api-token-dev" } else { "api-token" })
    }

    /// The single-instance lock (S14): held by a running app for as long as it runs.
    pub fn lock_path(&self) -> PathBuf {
        self.root.join(if self.is_dev { "lock-dev" } else { "lock" })
    }

    /// Takes the single-instance lock (S14, plan §3 "lock"): an advisory lock on the `lock`
    /// file, released by the system when the process ends however it ends (no stale lock after
    /// a crash). A second app on the same data dir is refused before it takes the terminal;
    /// a dev run and a normal run lock different files, as they share no other file either.
    pub fn lock(&self) -> Result<InstanceLock> {
        let path = self.lock_path();
        let file = std::fs::OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .open(&path)
            .map_err(io_error(&path))?;
        match file.try_lock() {
            Ok(()) => Ok(InstanceLock { _file: file }),
            Err(std::fs::TryLockError::WouldBlock) => Err(StoreError::AlreadyRunning(self.root.clone())),
            Err(std::fs::TryLockError::Error(error)) => Err(io_error(&path)(error)),
        }
    }

    /// The owner-only file holding the Anthropic key of ✦ refine: the desktop's file name
    /// (`KEY_FILE` in `desktop/src-tauri/src/refine.rs`), in this app's own directory. The
    /// desktop's file is never read.
    pub fn anthropic_key_path(&self) -> PathBuf {
        self.root.join(if self.is_dev { "anthropic-api-key-dev" } else { "anthropic-api-key" })
    }
}

/// The held single-instance lock; dropping it (or the process ending) releases it.
#[derive(Debug)]
pub struct InstanceLock {
    _file: std::fs::File,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_app_a_data_dir_and_the_lock_goes_with_it() {
        let dir = tempfile::tempdir().expect("temp dir");
        let env = RunEnv { user_data_dir: Some(dir.path().to_path_buf()), is_dev: false };
        let data = DataDir::resolve(&env).expect("resolves");
        let held = data.lock().expect("the first app takes it");
        assert!(matches!(data.lock(), Err(StoreError::AlreadyRunning(path)) if path == dir.path()));
        // A dev run is another app with other files.
        let dev = DataDir::resolve(&RunEnv { is_dev: true, ..env }).expect("resolves");
        let dev_held = dev.lock().expect("a dev run has its own lock");
        drop(held);
        let _again = data.lock().expect("released when the first app ends");
        drop(dev_held);
    }

    #[test]
    fn the_override_wins_and_dev_switches_the_file_names() {
        let env = RunEnv { user_data_dir: Some("/tmp/x".into()), is_dev: false };
        let dir = DataDir::resolve(&env).expect("resolves");
        assert_eq!(dir.db_path(), PathBuf::from("/tmp/x/twozero.db"));
        assert_eq!(dir.blobs_dir(), PathBuf::from("/tmp/x/blobs"));
        assert_eq!(dir.settings_path(), PathBuf::from("/tmp/x/settings.json"));

        let dev = DataDir::resolve(&RunEnv { is_dev: true, ..env }).expect("resolves");
        assert_eq!(dev.db_path(), PathBuf::from("/tmp/x/twozero-dev.db"));
        assert_eq!(dev.blobs_dir(), PathBuf::from("/tmp/x/blobs-dev"));
    }

    /// The saved server and the token decide where the database is synced to.
    #[test]
    fn a_dev_run_and_a_normal_run_share_no_file() {
        let env = RunEnv { user_data_dir: Some("/tmp/x".into()), is_dev: false };
        let normal = DataDir::resolve(&env).expect("resolves");
        let dev = DataDir::resolve(&RunEnv { is_dev: true, ..env }).expect("resolves");
        assert_eq!(normal.api_token_path(), PathBuf::from("/tmp/x/api-token"));
        assert_eq!(dev.settings_path(), PathBuf::from("/tmp/x/settings-dev.json"));
        assert_eq!(dev.api_token_path(), PathBuf::from("/tmp/x/api-token-dev"));
        assert_eq!(normal.anthropic_key_path(), PathBuf::from("/tmp/x/anthropic-api-key"));
        assert_eq!(dev.anthropic_key_path(), PathBuf::from("/tmp/x/anthropic-api-key-dev"));
        let files = |dir: &DataDir| {
            [
                dir.db_path(),
                dir.blobs_dir(),
                dir.settings_path(),
                dir.api_token_path(),
                dir.anthropic_key_path(),
                dir.lock_path(),
            ]
        };
        for file in files(&dev) {
            assert!(!files(&normal).contains(&file), "{} is shared", file.display());
        }
    }

    #[test]
    fn the_default_dir_is_the_terminal_apps_own_never_the_desktops() {
        let dir = DataDir::resolve(&RunEnv::default()).expect("a home directory exists");
        let root = dir.root().to_string_lossy().into_owned();
        assert!(root.ends_with(if cfg!(target_os = "macos") { DATA_DIR_ID } else { APP_NAME }), "{root}");
        assert!(!root.contains("com.twozero.desktop"), "{root}");
    }
}
