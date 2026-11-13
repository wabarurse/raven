//! The API token of this device (plan §3, owner decision 6): the server's `RAVEN_API_TOKEN`,
//! kept in an owner-only file (`api-token`, mode 0600) in the data dir — never in
//! `settings.json`, never in the database.
//!
//! Everything goes through [`TokenStore`], so a keychain backend can replace the file without
//! touching a caller. `RAVEN_API_TOKEN` in the environment wins for that run and is never
//! written to disk ([`resolve`]).
//!
//! A token is carried as a [`Secret`]: its `Debug` output is redacted, so it cannot reach a
//! log, a panic message or a test failure by accident.

use std::io::Write as _;
use std::path::{Path, PathBuf};

use crate::{Result, io_error};

/// A token. Compares and clones like a string; prints as `Secret(…)`.
#[derive(Clone, Default, PartialEq, Eq)]
pub struct Secret(String);

impl Secret {
    /// Trims, like `saveApiToken` in `shared/ui/src/lib/config.ts`.
    pub fn new(value: impl AsRef<str>) -> Self {
        Self(value.as_ref().trim().to_owned())
    }

    /// The token itself. Only the HTTP client and the token store may call this.
    pub fn expose(&self) -> &str {
        &self.0
    }

    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }

    /// What a screen shows instead: one bullet per character, like a password field.
    pub fn masked(&self) -> String {
        "•".repeat(self.0.chars().count())
    }
}

impl std::fmt::Debug for Secret {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(if self.0.is_empty() { "Secret(empty)" } else { "Secret(…)" })
    }
}

/// Where a device keeps its token. An empty [`Secret`] means "none".
pub trait TokenStore: Send {
    fn load(&self) -> Result<Secret>;
    /// Stores the token; an empty one removes what was stored.
    fn save(&self, token: &Secret) -> Result<()>;
}

/// The `api-token` file: the token and a newline, readable and writable by the owner only.
#[derive(Clone, Debug)]
pub struct FileTokenStore {
    path: PathBuf,
}

impl FileTokenStore {
    pub fn new(path: PathBuf) -> Self {
        Self { path }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }
}

#[cfg(unix)]
fn owner_only(options: &mut std::fs::OpenOptions) {
    use std::os::unix::fs::OpenOptionsExt as _;
    options.mode(0o600);
}

#[cfg(not(unix))]
fn owner_only(_: &mut std::fs::OpenOptions) {}

/// Narrows a file someone widened (a restore from backup, a careless `chmod`) back to 0600.
#[cfg(unix)]
fn tighten(path: &Path) -> std::io::Result<()> {
    use std::os::unix::fs::PermissionsExt as _;
    let mode = std::fs::metadata(path)?.permissions().mode();
    if mode & 0o077 != 0 {
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))?;
    }
    Ok(())
}

#[cfg(not(unix))]
fn tighten(_: &Path) -> std::io::Result<()> {
    Ok(())
}

impl TokenStore for FileTokenStore {
    fn load(&self) -> Result<Secret> {
        match std::fs::read_to_string(&self.path) {
            Ok(text) => {
                tighten(&self.path).map_err(io_error(&self.path))?;
                Ok(Secret::new(text))
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(Secret::default()),
            Err(error) => Err(io_error(&self.path)(error)),
        }
    }

    fn save(&self, token: &Secret) -> Result<()> {
        if token.is_empty() {
            return match std::fs::remove_file(&self.path) {
                Err(error) if error.kind() != std::io::ErrorKind::NotFound => {
                    Err(io_error(&self.path)(error))
                }
                _ => Ok(()),
            };
        }
        // Written to an owner-only sibling and renamed over the old file: the token is never
        // on disk with wider permissions, and a crash mid-write leaves the previous one.
        let temp = self.path.with_extension("tmp");
        let _ = std::fs::remove_file(&temp);
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create_new(true);
        owner_only(&mut options);
        let mut file = options.open(&temp).map_err(io_error(&temp))?;
        file.write_all(format!("{}\n", token.expose()).as_bytes()).map_err(io_error(&temp))?;
        file.sync_all().map_err(io_error(&temp))?;
        drop(file);
        std::fs::rename(&temp, &self.path).map_err(io_error(&self.path))
    }
}

/// The token this run uses, and whether the environment supplied it.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ApiToken {
    pub value: Secret,
    /// `RAVEN_API_TOKEN` is set: it wins for this run, and the stored token is left alone.
    pub from_env: bool,
}

/// `RAVEN_API_TOKEN` when it is set and not blank, otherwise what the store holds.
pub fn resolve(env_token: Option<&str>, store: &dyn TokenStore) -> Result<ApiToken> {
    let from_env = Secret::new(env_token.unwrap_or_default());
    if !from_env.is_empty() {
        return Ok(ApiToken { value: from_env, from_env: true });
    }
    Ok(ApiToken { value: store.load()?, from_env: false })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn store() -> (tempfile::TempDir, FileTokenStore) {
        let dir = tempfile::tempdir().expect("temp dir");
        let store = FileTokenStore::new(dir.path().join("api-token"));
        (dir, store)
    }

    #[test]
    fn a_token_round_trips_trimmed_and_clearing_removes_the_file() {
        let (_dir, store) = store();
        assert!(store.load().expect("loads").is_empty(), "a missing file is no token");
        store.save(&Secret::new("  s3cret-token \n")).expect("saves");
        assert_eq!(std::fs::read_to_string(store.path()).expect("reads"), "s3cret-token\n");
        assert_eq!(store.load().expect("loads").expose(), "s3cret-token");
        assert!(!store.path().with_extension("tmp").exists());

        store.save(&Secret::new("replaced")).expect("saves again");
        assert_eq!(store.load().expect("loads").expose(), "replaced");

        store.save(&Secret::default()).expect("clears");
        assert!(!store.path().exists());
        store.save(&Secret::default()).expect("clearing twice is fine");
    }

    #[cfg(unix)]
    #[test]
    fn the_file_is_owner_only_and_a_widened_one_is_narrowed_on_read() {
        use std::os::unix::fs::PermissionsExt as _;
        let (_dir, store) = store();
        store.save(&Secret::new("s3cret")).expect("saves");
        let mode = |path: &Path| std::fs::metadata(path).expect("metadata").permissions().mode() & 0o777;
        assert_eq!(mode(store.path()), 0o600);

        std::fs::set_permissions(store.path(), std::fs::Permissions::from_mode(0o644)).expect("chmod");
        assert_eq!(store.load().expect("loads").expose(), "s3cret");
        assert_eq!(mode(store.path()), 0o600);
    }

    #[test]
    fn the_environment_wins_and_is_never_written() {
        let (_dir, store) = store();
        store.save(&Secret::new("stored")).expect("saves");
        let token = resolve(Some(" from-env "), &store).expect("resolves");
        assert_eq!((token.value.expose(), token.from_env), ("from-env", true));
        assert_eq!(std::fs::read_to_string(store.path()).expect("reads"), "stored\n");

        for blank in [None, Some(""), Some("   ")] {
            let token = resolve(blank, &store).expect("resolves");
            assert_eq!((token.value.expose(), token.from_env), ("stored", false));
        }
    }

    #[test]
    fn a_secret_never_prints_itself() {
        let secret = Secret::new("hunter2-hunter2");
        assert_eq!(format!("{secret:?}"), "Secret(…)");
        assert_eq!(
            format!("{:?}", ApiToken { value: secret.clone(), from_env: false }).contains("hunter2"),
            false
        );
        assert_eq!(secret.masked(), "•••••••••••••••");
        assert_eq!(format!("{:?}", Secret::default()), "Secret(empty)");
    }
}
