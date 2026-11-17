//! The command line (S15: the desktop's run configuration, same names and meaning; v2 plan §4:
//! `raven-tui settings [path|set|check]`).

use clap::{Parser, Subcommand};
use raven_core::ident::APP_NAME;

#[derive(Debug, Parser)]
#[command(
    name = APP_NAME,
    version,
    about = "raven notes in a terminal",
    after_help = "Files:\n  \
        ~/.raven/settings.toml  the server, its api token, the openai key, refine, display, graph\n  \
        ~/.raven/raven.db       the notes (dev runs use ~/.raven/dev/)\n\n\
        Environment (wins for its run, never written):\n  \
        RAVEN_API_URL         the server, instead of server_url\n  \
        RAVEN_API_TOKEN       the api token, instead of api_token\n  \
        RAVEN_USER_DATA_DIR   keep everything in this directory instead of ~/.raven\n  \
        IS_DEV=true           use ~/.raven/dev/ and the local server; never the production one\n  \
        RAVEN_TEST_API_URL    pin the server to a loopback address (self-test, headless runs)\n  \
        RAVEN_HEADLESS=1      never take over the terminal; only --self-test and settings run"
)]
pub struct Cli {
    /// Check the store, the blob dir, the settings file and the network guard, print a report and exit 0 or 1.
    #[arg(long)]
    pub self_test: bool,
    #[command(subcommand)]
    pub command: Option<Command>,
}

#[derive(Debug, Subcommand)]
pub enum Command {
    /// Open ~/.raven/settings.toml in $VISUAL / $EDITOR / vi (or: path, set, check).
    Settings {
        #[command(subcommand)]
        action: Option<SettingsAction>,
    },
}

#[derive(Debug, Subcommand)]
pub enum SettingsAction {
    /// Print the path of settings.toml.
    Path,
    /// Set one key, keeping every comment. A VALUE of `-` is read from stdin (keeps a secret
    /// out of the shell's history).
    Set {
        /// server_url, api_token, openai_api_key, refine.model, display.images, graph.tags, …
        key: String,
        value: String,
    },
    /// Parse the file, then ask the server for /health and one authenticated sync request.
    Check,
}
