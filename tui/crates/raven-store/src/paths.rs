//! Where the terminal app keeps its files (v2 plan §4). Its own directory — never the desktop's.
//!
//! ```text
//! ~/.raven/                 0700   (RAVEN_USER_DATA_DIR replaces it, D6)
//!   settings.toml           0600   what the owner edits (`settings.rs`)
//!   raven.db (+ -wal, -shm) 0600   notes, files, sync_state
//!   blobs/                  0700   attachment bytes
//!   state.json              0600   what raven remembers by itself (`state.rs`)
//!   undo/                   0700   persistent undo (V5)
//!   lock                           the single-instance lock (S14)
//!   anthropic-api-key       0600   ✦ refine's key until V2 moves refine to OpenAI
//!   dev/                    0700   the same layout for IS_DEV=true (D5)
//! ```
//!
//! A dev run (`make tui`) and a normal run share no file: a server or a token set in one is
//! never read by the other, so the dev database cannot be synced with the other's server.

use std::path::{Path, PathBuf};

use raven_core::ident::{APP_NAME, LEGACY_DATA_DIR_ID, RAVEN_DIR};

use crate::{Result, StoreError, io_error};

/// The run configuration read from the environment, with the desktop's variable names (S15).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct RunEnv {
    /// `RAVEN_USER_DATA_DIR`: replaces `~/.raven`. Every test sets it.
    pub user_data_dir: Option<PathBuf>,
    /// `IS_DEV=true`: the `dev/` dir and the local server.
    pub is_dev: bool,
    /// `RAVEN_TUI_LEGACY_DIR`: where the migration looks for the v1 data dir (tests).
    pub legacy_dir: Option<PathBuf>,
}

impl RunEnv {
    pub fn from_process() -> Self {
        let var = |name: &str| std::env::var(name).ok().filter(|value| !value.is_empty());
        Self {
            user_data_dir: var("RAVEN_USER_DATA_DIR").map(PathBuf::from),
            is_dev: var("IS_DEV").as_deref() == Some("true"),
            legacy_dir: var("RAVEN_TUI_LEGACY_DIR").map(PathBuf::from),
        }
    }

    /// The v1 data dir the migration moves from (D3), if this run may look for one at all:
    /// `RAVEN_TUI_LEGACY_DIR` when set; nothing when `RAVEN_USER_DATA_DIR` is (a test, or a dir
    /// of the owner's choosing, never fills itself from the real one); otherwise
    /// `~/Library/Application Support/com.twozero.tui` (`$XDG_DATA_HOME/raven-tui` on Linux).
    pub fn legacy_dir(&self) -> Option<PathBuf> {
        if let Some(dir) = &self.legacy_dir {
            return Some(dir.clone());
        }
        if self.user_data_dir.is_some() {
            return None;
        }
        let base = directories::BaseDirs::new()?;
        Some(base.data_dir().join(if cfg!(target_os = "macos") { LEGACY_DATA_DIR_ID } else { APP_NAME }))
    }
}

/// The resolved data dir and the file names inside it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DataDir {
    /// `~/.raven` (or `RAVEN_USER_DATA_DIR`).
    base: PathBuf,
    is_dev: bool,
}

impl DataDir {
    /// Resolves the directory without touching the disk.
    pub fn resolve(env: &RunEnv) -> Result<Self> {
        let base = match &env.user_data_dir {
            Some(dir) => dir.clone(),
            None => directories::BaseDirs::new().ok_or(StoreError::NoDataDir)?.home_dir().join(RAVEN_DIR),
        };
        Ok(Self::at(base, env.is_dev))
    }

    /// The layout under `base` (`~/.raven`), the dev one under `base/dev`.
    pub fn at(base: PathBuf, is_dev: bool) -> Self {
        Self { base, is_dev }
    }

    /// Creates the directory, its `dev/` when this is a dev run, and the blob dir, all 0700.
    pub fn create(&self) -> Result<()> {
        for dir in [self.base.clone(), self.root(), self.blobs_dir()] {
            crate::fsx::create_dir_owner_only(&dir)?;
        }
        Ok(())
    }

    /// `~/.raven` (or `RAVEN_USER_DATA_DIR`), whatever the run.
    pub fn base(&self) -> &Path {
        &self.base
    }

    /// The directory this run keeps its files in: `base`, or `base/dev` for a dev run.
    pub fn root(&self) -> PathBuf {
        if self.is_dev { self.base.join("dev") } else { self.base.clone() }
    }

    pub fn is_dev(&self) -> bool {
        self.is_dev
    }

    pub fn db_path(&self) -> PathBuf {
        self.root().join("raven.db")
    }

    pub fn blobs_dir(&self) -> PathBuf {
        self.root().join("blobs")
    }

    /// What the owner edits (`settings.rs`).
    pub fn settings_path(&self) -> PathBuf {
        self.root().join("settings.toml")
    }

    /// What raven remembers by itself (`state.rs`).
    pub fn state_path(&self) -> PathBuf {
        self.root().join("state.json")
    }

    /// Persistent undo, one file a note (V5).
    pub fn undo_dir(&self) -> PathBuf {
        self.root().join("undo")
    }

    /// The single-instance lock (S14): held by a running app for as long as it runs.
    pub fn lock_path(&self) -> PathBuf {
        self.root().join("lock")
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
            Err(std::fs::TryLockError::WouldBlock) => Err(StoreError::AlreadyRunning(self.root())),
            Err(std::fs::TryLockError::Error(error)) => Err(io_error(&path)(error)),
        }
    }

    /// The owner-only file holding the Anthropic key of ✦ refine until V2 replaces it with
    /// `openai_api_key` in settings.toml. The desktop's file is never read, and the migration
    /// does not carry the v1 one over.
    pub fn anthropic_key_path(&self) -> PathBuf {
        self.root().join("anthropic-api-key")
    }

    /// Narrows the database files to 0600 (SQLite creates them with the umask's mode, and
    /// gives `-wal` / `-shm` the main file's).
    pub fn secure_db_files(&self) -> std::io::Result<()> {
        for suffix in ["", "-wal", "-shm"] {
            let path = PathBuf::from(format!("{}{suffix}", self.db_path().display()));
            if path.exists() {
                crate::fsx::tighten(&path, false)?;
            }
        }
        Ok(())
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

    fn env(dir: &Path) -> RunEnv {
        RunEnv { user_data_dir: Some(dir.to_path_buf()), ..RunEnv::default() }
    }

    #[test]
    fn one_app_a_data_dir_and_the_lock_goes_with_it() {
        let dir = tempfile::tempdir().expect("temp dir");
        let data = DataDir::resolve(&env(dir.path())).expect("resolves");
        data.create().expect("creates");
        let held = data.lock().expect("the first app takes it");
        assert!(matches!(data.lock(), Err(StoreError::AlreadyRunning(path)) if path == dir.path()));
        // A dev run is another app with other files.
        let dev = DataDir::resolve(&RunEnv { is_dev: true, ..env(dir.path()) }).expect("resolves");
        dev.create().expect("creates");
        let dev_held = dev.lock().expect("a dev run has its own lock");
        drop(held);
        let _again = data.lock().expect("released when the first app ends");
        drop(dev_held);
    }

    #[test]
    fn the_override_wins_and_dev_is_a_subdirectory() {
        let normal = DataDir::resolve(&env(Path::new("/tmp/x"))).expect("resolves");
        assert_eq!(normal.db_path(), PathBuf::from("/tmp/x/raven.db"));
        assert_eq!(normal.blobs_dir(), PathBuf::from("/tmp/x/blobs"));
        assert_eq!(normal.settings_path(), PathBuf::from("/tmp/x/settings.toml"));
        assert_eq!(normal.state_path(), PathBuf::from("/tmp/x/state.json"));
        assert_eq!(normal.undo_dir(), PathBuf::from("/tmp/x/undo"));
        assert_eq!(normal.lock_path(), PathBuf::from("/tmp/x/lock"));

        let dev = DataDir::resolve(&RunEnv { is_dev: true, ..env(Path::new("/tmp/x")) }).expect("resolves");
        assert_eq!(dev.base(), Path::new("/tmp/x"));
        assert_eq!(dev.db_path(), PathBuf::from("/tmp/x/dev/raven.db"));
        assert_eq!(dev.settings_path(), PathBuf::from("/tmp/x/dev/settings.toml"));
    }

    /// The server and the token decide where the database is synced to.
    #[test]
    fn a_dev_run_and_a_normal_run_share_no_file() {
        let normal = DataDir::resolve(&env(Path::new("/tmp/x"))).expect("resolves");
        let dev = DataDir::resolve(&RunEnv { is_dev: true, ..env(Path::new("/tmp/x")) }).expect("resolves");
        let files = |dir: &DataDir| {
            [
                dir.db_path(),
                dir.blobs_dir(),
                dir.settings_path(),
                dir.state_path(),
                dir.undo_dir(),
                dir.anthropic_key_path(),
                dir.lock_path(),
            ]
        };
        for file in files(&dev) {
            assert!(file.starts_with("/tmp/x/dev/"), "{}", file.display());
            assert!(!files(&normal).contains(&file), "{} is shared", file.display());
        }
    }

    #[test]
    fn the_default_dir_is_dot_raven_in_home_never_the_desktops() {
        let dir = DataDir::resolve(&RunEnv::default()).expect("a home directory exists");
        let root = dir.root().to_string_lossy().into_owned();
        assert!(root.ends_with("/.raven"), "{root}");
        assert!(!root.contains("com.twozero"), "{root}");
    }

    /// No test, and no run with its own data dir, migrates from the real v1 folder.
    #[test]
    fn the_legacy_dir_is_looked_for_only_without_an_override() {
        let pinned = RunEnv { user_data_dir: Some("/tmp/x".into()), ..RunEnv::default() };
        assert_eq!(pinned.legacy_dir(), None);
        let named = RunEnv { legacy_dir: Some("/tmp/old".into()), ..pinned };
        assert_eq!(named.legacy_dir(), Some(PathBuf::from("/tmp/old")));
        let default = RunEnv::default().legacy_dir().expect("a data dir exists");
        let default = default.to_string_lossy();
        assert!(default.ends_with(if cfg!(target_os = "macos") { "com.twozero.tui" } else { "raven-tui" }));
    }

    #[cfg(unix)]
    #[test]
    fn the_dirs_are_created_owner_only() {
        let dir = tempfile::tempdir().expect("temp dir");
        let base = dir.path().join(".raven");
        let dev = DataDir::at(base.clone(), true);
        dev.create().expect("creates");
        for path in [base.clone(), base.join("dev"), base.join("dev/blobs")] {
            assert_eq!(crate::fsx::mode(&path), Some(0o700), "{}", path.display());
        }
        assert!(!base.join("blobs").exists(), "a dev run creates only dev/");
    }
}
