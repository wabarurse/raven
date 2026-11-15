//! The built binary in a pseudo-terminal: what it writes is read back through a terminal
//! emulator, what it is sent are the bytes a terminal sends (plan §5). Every run gets a fresh
//! temp data dir, a cleared environment and the loopback guard.
//!
//! One file per concern; a phase that adds one adds a file and a `mod` line here.

mod acceptance;
mod clipboard;
mod export_pdf;
mod graph;
mod hnote_preview;
mod hnotes;
mod images;
mod install;
mod links_tables_folds;
mod live_preview;
mod panic;
mod refine;
mod resize;
mod roundtrip;
mod self_test;
mod settings_toml;
mod signals;
mod start_quit;
mod sync;
mod undo_redo;
mod workspace;

use raven_testkit::TempData;
use raven_testkit::pty::Session;

/// The binary cargo built for this test run.
pub const BIN: &str = env!("CARGO_BIN_EXE_raven-tui");

/// What a legacy (xterm) terminal sends for the keys the suite presses.
pub mod keys {
    pub const CTRL_N: &str = "\x0e";
    pub const CTRL_Q: &str = "\x11";
    pub const CTRL_A: &str = "\x01";
    pub const ENTER: &str = "\r";
    pub const ESC: &str = "\x1b";
    pub const F1: &str = "\x1bOP";
    pub const F2: &str = "\x1bOQ";
    pub const F5: &str = "\x1b[15~";
    pub const F6: &str = "\x1b[17~";
    pub const F12: &str = "\x1b[24~";
    pub const CTRL_END: &str = "\x1b[1;5F";

    /// A left-button press and release at a 0-based cell, as SGR mouse reports.
    pub fn click(column: u16, row: u16) -> String {
        format!("\x1b[<0;{0};{1}M\x1b[<0;{0};{1}m", column + 1, row + 1)
    }

    /// Text inside paste brackets.
    pub fn paste(text: &str) -> String {
        format!("\x1b[200~{text}\x1b[201~")
    }
}

pub fn start(data: &TempData, cols: u16, rows: u16) -> Session {
    start_with(data, cols, rows, &[])
}

pub fn start_with(data: &TempData, cols: u16, rows: u16, env: &[(&str, &str)]) -> Session {
    Session::spawn(BIN, &[], data, cols, rows, env)
}

/// Starts the app, makes a note and types `text` into it; returns once the text is on screen.
pub fn start_and_write(data: &TempData, text: &str, env: &[(&str, &str)]) -> Session {
    let mut session = start_with(data, 100, 30, env);
    session.wait_for_text("no notes yet");
    session.send("+");
    session.wait_for_text("new note (1)");
    session.send(text);
    session.wait_for_text(text);
    session
}

/// Starts the app again on the same data dir, opens the first note and returns its screen.
pub fn relaunch_and_read(data: &TempData, expect: &str) -> String {
    let mut session = start(data, 100, 30);
    session.wait_for_text("new note (1)");
    session.send(keys::ENTER);
    let screen = session.wait_for_text(expect);
    session.send(keys::CTRL_Q);
    assert_eq!(session.wait_exit(), 0);
    screen
}
