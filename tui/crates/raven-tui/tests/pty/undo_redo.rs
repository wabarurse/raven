//! Undo and redo on the real binary with the vim editor (v2 §1.3, phase V5), in the bytes
//! terminals send. The V5 acceptance run: `ifoo<Esc>u` then Ctrl-R; Ctrl-Z (`1A`) and Ctrl-Y
//! (`19`) in Insert mode; `dd` `p` `.`; a macro; the note left and opened again; quit and
//! relaunch, then `u` undoes the last change made before the quit; the autosave is in the
//! database 800 ms after a change.
//!
//! Apple Terminal (no kitty keyboard protocol) sends Ctrl-Z as `1A`, Ctrl-Y `19`, Ctrl-R `12`,
//! Esc a lone `1B` (in a read of its own), and Ctrl-Shift-Z as `1A` too. A kitty-protocol
//! terminal sends `CSI 122;5u` (Ctrl-Z), `CSI 122;6u` (Ctrl-Shift-Z), `CSI 114;5u` (Ctrl-R),
//! `CSI 27u` (Esc) and `CSI 122;9u` (⌘Z, where the terminal passes ⌘).

use raven_store::Store;
use raven_testkit::TempData;
use raven_testkit::pty::Session;

use crate::Keys as _;
use crate::{keys, start, start_and_write, start_with};

const CTRL_Z: &str = "\x1a";
const CTRL_Y: &str = "\x19";
const CTRL_R: &str = "\x12";

fn nap(ms: u64) {
    std::thread::sleep(std::time::Duration::from_millis(ms));
}

/// A lone Esc: its own read, so it is not taken for Alt + the next key (v2 §1.6).
fn esc(session: &mut Session) {
    nap(80);
    session.send(keys::ESC);
    nap(80);
}

/// The open note's text as the store has it, once it is `want` (autosave runs 800 ms after
/// the last change).
fn wait_db(data: &TempData, want: &str) {
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    loop {
        let store = Store::open(&data.db_path()).expect("the database opens");
        let notes = store.list_notes().expect("the notes can be read");
        if notes.iter().any(|note| note.title == "new note (1)" && note.content == want) {
            return;
        }
        let seen: Vec<&str> = notes.iter().map(|note| note.content.as_str()).collect();
        assert!(std::time::Instant::now() < deadline, "the store never held {want:?}: {seen:?}");
        nap(50);
    }
}

/// The note's first text row (under the page header and the title row), trimmed.
fn first_row(screen: &str) -> String {
    let line = screen.lines().nth(5).unwrap_or("");
    line.chars().skip(6).collect::<String>().split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Opens the list row titled `title` (`gg`, `j`s, Enter), wherever the list's held order put it.
fn open_row(session: &mut Session, title: &str) {
    let screen = session.wait_for_text(title);
    let row = screen
        .lines()
        .skip(2)
        // Skip the date groups' headers (`  today  2 notes`): a note row ends with its time.
        .filter(|line| {
            let mut words = line.split_whitespace().rev();
            !(matches!(words.next(), Some("note" | "notes"))
                && words.next().is_some_and(|n| n.chars().all(|c| c.is_ascii_digit())))
        })
        .take_while(|line| !line.starts_with('─'))
        .position(|line| line.contains(title))
        .unwrap_or_else(|| panic!("{title} is not listed:\n{screen}"));
    session.send(&format!("gg{}\r", "j".repeat(row)));
}

fn wait_first_row(session: &Session, want: &str) {
    session.wait_for(&format!("the note to read {want:?}"), |screen| first_row(screen) == want);
}

#[cfg(unix)]
#[test]
fn apple_terminal_bytes_undo_and_redo_across_autosave_pages_and_a_relaunch() {
    let data = TempData::new();
    // `A` on the list: a new note in Insert mode.
    let mut session = start_and_write(&data, "foo", &[]);
    assert!(session.screen().contains("INSERT"), "{}", session.screen());
    esc(&mut session);
    session.wait_for_text("NORMAL");
    // `u`, then Ctrl-R: the insert session is one step.
    session.send("u");
    wait_first_row(&session, "");
    session.send(CTRL_R);
    wait_first_row(&session, "foo");
    wait_db(&data, "foo");

    // Ctrl-Z and Ctrl-Y in Insert mode: the run so far, back and again.
    session.send("A bar");
    wait_first_row(&session, "foo bar");
    session.send(CTRL_Z);
    wait_first_row(&session, "foo");
    assert!(session.screen().contains("INSERT"), "Insert mode stays");
    session.send(CTRL_Y);
    wait_first_row(&session, "foo bar");
    esc(&mut session);
    // Ctrl-Z in Normal mode is an undo too (it never suspends); Ctrl-Shift-Z sends the same byte.
    session.send(CTRL_Z);
    wait_first_row(&session, "foo");
    session.send(CTRL_R);
    wait_first_row(&session, "foo bar");
    wait_db(&data, "foo bar");

    // `dd`, `p`, `.` on two lines: three steps.
    session.send("o2");
    esc(&mut session);
    wait_db(&data, "foo bar\n2");
    session.send("ggdd");
    wait_first_row(&session, "2");
    session.send("p");
    session.send(".");
    wait_db(&data, "2\nfoo bar\nfoo bar");
    session.send("u");
    wait_db(&data, "2\nfoo bar");
    session.send("uu");
    wait_db(&data, "foo bar\n2");

    // A macro: recorded once, played once, undone as one step.
    session.send("ggqaA;");
    esc(&mut session);
    session.send("jq@a");
    wait_db(&data, "foo bar;\n2;");
    session.send("u");
    wait_db(&data, "foo bar;\n2");

    // Leave the note (`Q`), write another, come back: the first note's undo is still there.
    session.send(keys::BACK);
    session.wait_for_text("NORMAL  1/1");
    session.send(keys::NEW);
    session.wait_for_text("new note (2)");
    session.send("second");
    esc(&mut session);
    session.send(keys::BACK);
    session.wait_for_text("2 notes");
    open_row(&mut session, "new note (1)");
    wait_first_row(&session, "foo bar;");
    session.send("u");
    wait_db(&data, "foo bar\n2");
    session.send(CTRL_R);
    wait_db(&data, "foo bar;\n2");

    // Quit and relaunch: `u` undoes the last change made before the quit (the undo file).
    session.quit();
    assert_eq!(session.wait_exit(), 0);
    assert!(data.path().join("undo").read_dir().is_ok_and(|mut dir| dir.next().is_some()), "an undo file");
    let mut session = start(&data, 100, 30);
    open_row(&mut session, "new note (1)");
    wait_first_row(&session, "foo bar;");
    session.send("u");
    wait_db(&data, "foo bar\n2");
    // And the steps before it: the `o2` that made the second line.
    session.send("u");
    wait_db(&data, "foo bar");
    session.send(CTRL_R);
    wait_db(&data, "foo bar\n2");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}

#[cfg(unix)]
#[test]
fn kitty_protocol_bytes_undo_redo_and_leave_insert_mode() {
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
    wait_first_row(&session, "abc");
    session.send("\x1b[27u"); // Esc
    session.wait_for_text("NORMAL");
    session.send("u");
    wait_first_row(&session, "");
    session.send("\x1b[114;5u"); // Ctrl-R
    wait_first_row(&session, "abc");
    session.send("\x1b[122;5u"); // Ctrl-Z
    wait_first_row(&session, "");
    session.send("\x1b[122;6u"); // Ctrl-Shift-Z
    wait_first_row(&session, "abc");
    session.send("\x1b[122;9u"); // ⌘Z
    wait_first_row(&session, "");
    session.send("\x1b[122;10u"); // ⌘⇧Z
    wait_first_row(&session, "abc");
    // In Insert mode the chords act on the insert run.
    session.send("Ix");
    wait_first_row(&session, "xabc");
    session.send("\x1b[122;5u");
    wait_first_row(&session, "abc");
    session.send("\x1b[122;6u");
    wait_first_row(&session, "xabc");
    session.send("\x1b[27u");
    session.wait_for_text("NORMAL");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
    wait_db(&data, "xabc");
}

#[cfg(unix)]
#[test]
fn the_cursor_shape_follows_the_mode() {
    let data = TempData::new();
    let mut session = start_and_write(&data, "shape", &[]);
    // Insert mode: a bar (DECSCUSR 6); Normal mode: a block (2); Replace (`gR`): underline (4).
    let raw = String::from_utf8_lossy(&session.raw()).into_owned();
    assert!(raw.contains("\x1b[6 q"), "a bar in Insert mode");
    esc(&mut session);
    session.wait_for_text("NORMAL");
    session.send("gR");
    session.wait_for_text("REPLACE");
    let raw = String::from_utf8_lossy(&session.raw()).into_owned();
    let (bar, block, underline) = (raw.rfind("\x1b[6 q"), raw.rfind("\x1b[2 q"), raw.rfind("\x1b[4 q"));
    assert!(
        block > bar && underline > block,
        "bar, then block, then underline: {bar:?} {block:?} {underline:?}"
    );
    esc(&mut session);
    session.quit();
    assert_eq!(session.wait_exit(), 0);
    // Leaving gives the terminal its own cursor back.
    let raw = String::from_utf8_lossy(&session.raw()).into_owned();
    assert!(raw.rfind("\x1b[0 q") > raw.rfind("\x1b[2 q"), "the shape is reset on exit");
}
