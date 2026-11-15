//! The names the owner may still change (plan §7, decisions 1 and 2; v2 plan §4). Everything
//! else derives from these; a test in `raven-tui` pins the binary name to [`APP_NAME`].

/// Binary name, the v1 Linux data-dir name (`$XDG_DATA_HOME/<APP_NAME>/`) and the name shown to
/// the user.
pub const APP_NAME: &str = "raven-tui";

/// The data dir under the home directory (v2 plan §4): `~/.raven`.
pub const RAVEN_DIR: &str = ".raven";

/// The v1 macOS data dir (`~/Library/Application Support/<LEGACY_DATA_DIR_ID>/`), which the
/// migration moves into `~/.raven` (D3). Deliberately never the desktop's
/// `com.twozero.desktop.v2`: the terminal app never reads or writes the desktop's files.
pub const LEGACY_DATA_DIR_ID: &str = "com.twozero.tui";

/// The name the explorer shows above the list (the desktop's `vaultName`).
pub const VAULT_NAME: &str = "raven";
