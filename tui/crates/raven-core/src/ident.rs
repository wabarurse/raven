//! The two names the owner may still change (plan §7, decisions 1 and 2). Everything else
//! derives from these; a test in `raven-tui` pins the binary name to [`APP_NAME`].

/// Binary name, the Linux data-dir name (`$XDG_DATA_HOME/<APP_NAME>/`) and the name shown to the user.
pub const APP_NAME: &str = "raven-tui";

/// macOS data-dir identifier (`~/Library/Application Support/<DATA_DIR_ID>/`). Deliberately not the
/// desktop's `com.twozero.desktop.v2`: the terminal app never reads or writes the desktop's files.
pub const DATA_DIR_ID: &str = "com.twozero.tui";

/// The name the explorer shows above the list (the desktop's `vaultName`).
pub const VAULT_NAME: &str = "raven";
