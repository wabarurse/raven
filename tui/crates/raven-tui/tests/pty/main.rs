//! The built binary in a pseudo-terminal: what it writes is read back through a terminal
//! emulator, what it is sent are the bytes a terminal sends (plan §5). Every run gets a fresh
//! temp data dir, a cleared environment and the loopback guard.
//!
//! One file per concern; a phase that adds one adds a file and a `mod` line here.

mod acceptance;
mod bottom_room;
mod clipboard;
mod copy_paste;
mod export_pdf;
mod graph;
mod graphics;
mod headings;
mod hnote_preview;
mod hnotes;
mod images;
mod install;
mod links_tables_folds;
mod list_page;
mod live_preview;
mod multi_instance;
mod panic;
mod refine;
mod resize;
mod roundtrip;
mod self_test;
mod settings_toml;
mod share_marks;
mod signals;
mod start_quit;
mod sync;
mod text_field_keys;
mod undo_redo;
mod wheel_pictures;
mod wrapped_paragraph;

use raven_testkit::TempData;
use raven_testkit::pty::Session;

/// The binary cargo built for this test run.
pub const BIN: &str = env!("CARGO_BIN_EXE_raven-tui");

/// What a legacy (xterm) terminal sends for the keys the suite presses.
pub mod keys {
    /// `A` on the list: a new note.
    pub const NEW: &str = "A";
    /// ⌥Space as Apple Terminal sends it: ESC SP with "Use Option as Meta key" on, U+00A0 off.
    pub const OPT_SPACE_META: &str = "\x1b ";
    pub const OPT_SPACE_NBSP: &str = "\u{a0}";
    /// `Q`: back from the editor page (v2 §1.3).
    pub const BACK: &str = "Q";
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

/// What a test does on any page, in bytes a terminal sends.
pub trait Keys {
    /// `:qa`: quits from any page.
    fn quit(&mut self);
    /// A `:` command from Normal mode on any page (Esc first: out of Insert mode, a bar or a
    /// popup). The editor's `:` is the vim engine's line, the list's the shell's.
    fn ex(&mut self, line: &str);
    /// The same, named for the editor page (it stays there).
    fn editor_ex(&mut self, line: &str);
    /// From the editor back to the list: Esc (Normal mode), then `Q`.
    fn back(&mut self);
}

impl Keys for Session {
    fn quit(&mut self) {
        self.ex("qa");
    }

    fn ex(&mut self, line: &str) {
        // Twice: the first may only close a bar or a popup. A lone ESC in its own read is Esc;
        // with the next byte in the same read it would be Alt + that key (v2 §1.6).
        for _ in 0..2 {
            self.send(keys::ESC);
            std::thread::sleep(std::time::Duration::from_millis(60));
        }
        self.send(&format!(":{line}\r"));
    }

    fn editor_ex(&mut self, line: &str) {
        self.ex(line);
    }

    fn back(&mut self) {
        self.send(keys::ESC);
        std::thread::sleep(std::time::Duration::from_millis(60));
        self.send(keys::BACK);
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
    session.send(keys::NEW);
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
    session.quit();
    assert_eq!(session.wait_exit(), 0);
    screen
}
