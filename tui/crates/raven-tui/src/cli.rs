//! The command line (S15: the desktop's run configuration, same names and meaning).

use clap::Parser;
use raven_core::ident::APP_NAME;

#[derive(Debug, Parser)]
#[command(
    name = APP_NAME,
    version,
    about = "raven notes in a terminal",
    after_help = "Environment:\n  \
        RAVEN_USER_DATA_DIR   keep the database, blobs and settings in this directory\n  \
        IS_DEV=true           use the dev database, settings and token (twozero-dev.db, …-dev)\n                        \
        and the local server; never the production one\n  \
        RAVEN_TEST_API_URL    pin the server to a loopback address (self-test, headless runs)\n  \
        RAVEN_HEADLESS=1      never take over the terminal; only --self-test runs"
)]
pub struct Cli {
    /// Check the store, the blob dir, the settings file and the network guard, print a report and exit 0 or 1.
    #[arg(long)]
    pub self_test: bool,
    /// mockup-pick (throwaway): the design gallery on sample data. Not a feature.
    #[arg(long, hide = true)]
    pub mockup_pick: bool,
}
