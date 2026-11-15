//! Undo and redo on the real binary, with the bytes terminals send (E16).
//!
//! Apple Terminal (no kitty keyboard protocol): Ctrl-Z is 0x1A, Ctrl-Y 0x19, and Ctrl-Shift-Z
//! is 0x1A too — the shift is lost, so redo is Ctrl-Y there; ⌘Z never reaches the program.
//! A kitty-protocol terminal sends `CSI 122;5u` (Ctrl-Z), `CSI 122;6u` (Ctrl-Shift-Z) and
//! `CSI 122;9u` (⌘Z, when the terminal passes ⌘), which the app reads as the desktop's chords.

use raven_testkit::TempData;
use raven_testkit::pty::Session;

use crate::Keys as _;
use crate::{keys, start_and_write, start_with};

const CTRL_Z: &str = "\x1a";
const CTRL_Y: &str = "\x19";
/// What Apple Terminal sends for Ctrl-Shift-Z: the same byte as Ctrl-Z.
const CTRL_SHIFT_Z_LEGACY: &str = "\x1a";

/// The editor page's text column at 100 wide: centred, 6 columns in.
const PANE_X: usize = 6;

/// The note's first text row (under the page header and the title row), trimmed.
fn row_text(screen: &str) -> String {
    let line = screen.lines().nth(5).unwrap_or("");
    line.chars().skip(PANE_X).collect::<String>().split_whitespace().collect::<Vec<_>>().join(" ")
}

fn body(session: &Session) -> String {
    row_text(&session.screen())
}

fn wait_body(session: &Session, want: &str) {
    session.wait_for(&format!("the note to read {want:?}"), |screen| row_text(screen) == want);
}

fn nap(ms: u64) {
    std::thread::sleep(std::time::Duration::from_millis(ms));
}

#[cfg(unix)]
#[test]
fn apple_terminal_bytes_undo_and_redo_across_autosave_and_pages() {
    let data = TempData::new();
    let mut session = start_and_write(&data, "hello", &[]);
    // A pause longer than the undo grouping and the autosave: two steps, saved in between.
    nap(1200);
    session.send(" world");
    wait_body(&session, "hello world");
    nap(1200);
    session.send(CTRL_Z);
    wait_body(&session, "hello");
    session.send(CTRL_Z);
    wait_body(&session, "");
    session.send(CTRL_Y);
    wait_body(&session, "hello");
    nap(1200); // autosaved again: the redo is still there
    session.send(CTRL_Y);
    wait_body(&session, "hello world");
    // Ctrl-Shift-Z in Apple Terminal is Ctrl-Z: it undoes (the help overlay says to use Ctrl-Y).
    session.send(CTRL_SHIFT_Z_LEGACY);
    wait_body(&session, "hello");
    session.send(CTRL_Y);
    wait_body(&session, "hello world");

    // Back to the list (Esc), a second note (`A`), back, and the first one again (`j`, Enter):
    // its undo is still there.
    session.send(keys::ESC);
    session.wait_for_text("NORMAL");
    session.send(keys::NEW);
    session.wait_for_text("new note (2)");
    session.send("second");
    wait_body(&session, "second");
    nap(1200);
    session.send(keys::ESC);
    session.wait_for_text("NORMAL");
    session.send("j\r");
    wait_body(&session, "hello world");
    session.send(CTRL_Z);
    wait_body(&session, "hello");
    session.send(keys::ESC);
    session.wait_for_text("NORMAL");
    session.send("k\r");
    wait_body(&session, "second");
    session.send(CTRL_Z);
    wait_body(&session, "");
    session.send(CTRL_Y);
    wait_body(&session, "second");
    // The editor's keys (`:help` from the command row) name the redo that works here.
    session.editor_ex("help");
    session.wait_for_text(" keys · editor ");
    let mut redo_row = false;
    for _ in 0..150 {
        let screen = session.screen();
        redo_row |= screen.contains("ctrl-y, ctrl-shift-z†           redo");
        if screen.contains("redo in every terminal") {
            break;
        }
        session.send("\x1b[B");
        nap(30);
    }
    let screen = session.wait_for_text("redo in every terminal");
    assert!(screen.contains("only with the kitty keyboard protocol"), "{screen}");
    assert!(redo_row, "the overlay's redo row reads ctrl-y, ctrl-shift-z†");
    session.send(keys::ESC);
    nap(1200);
    session.quit();
    assert_eq!(session.wait_exit(), 0);
    // What was saved is what was on screen when the app quit: the first note reads "hello".
    let mut session = crate::start(&data, 100, 30);
    session.wait_for_text("new note (1)");
    session.send("j\r"); // its row in the list (the newer note is above it)
    wait_body(&session, "hello");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}

#[cfg(unix)]
#[test]
fn kitty_protocol_bytes_redo_with_ctrl_shift_z_and_command_z_undoes() {
    let data = TempData::new();
    let mut session = start_with(&data, 100, 30, &[("KITTY_WINDOW_ID", "1")]);
    session.wait_for_text("no notes yet");
    // The app asked for the protocol's first level.
    assert!(
        session.raw().windows(5).any(|bytes| bytes == b"\x1b[>1u"),
        "the kitty keyboard protocol is asked for"
    );
    session.send(keys::NEW);
    session.wait_for_text("new note (1)");
    session.send("abc");
    wait_body(&session, "abc");
    session.send("\x1b[122;5u"); // Ctrl-Z
    wait_body(&session, "");
    session.send("\x1b[122;6u"); // Ctrl-Shift-Z
    wait_body(&session, "abc");
    session.send("\x1b[122;9u"); // ⌘Z
    wait_body(&session, "");
    session.send("\x1b[122;10u"); // ⌘⇧Z
    wait_body(&session, "abc");
    assert_eq!(body(&session), "abc");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}
