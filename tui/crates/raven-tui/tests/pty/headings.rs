//! The owner's 2026-11-16 report "# ## and ### sizing doesn't work", on the real binary.
//!
//! A terminal that sizes text (the kitty text-sizing protocol, OSC 66 — kitty 0.40+): it is
//! asked as the protocol says (three cursor position reports around `w=2` and `s=2` spaces),
//! answers by moving two cells each time, and then gets every character of `#` as a multicell
//! three times the size and of `##` twice (`ESC ] 66 ; s=N ; c BEL`), `###` as plain bold text;
//! the cursor lands on the sized characters (three cells each) and typing in a heading draws
//! the new character sized. A terminal whose reports do not move (Ghostty, iTerm2, WezTerm,
//! Apple Terminal as of this writing — whatever answers so) gets no OSC 66 beyond the question,
//! and the three levels styled apart. Nothing is seen on a real screen here: the bytes are.

use std::time::{Duration, Instant};

use raven_store::{NoteWrite, Store};
use raven_testkit::TempData;
use raven_testkit::pty::Session;

use crate::{keys, start_with};

const NOTE: &str = "# Title\n## Sub\n### Small\nbody line\n";
const DA1: &str = "\x1b[?62;c";
const CELL: &str = "\x1b[6;20;10t";

fn seed() -> TempData {
    let data = TempData::new();
    let mut store = Store::open(&data.db_path()).expect("the store opens");
    store
        .create_note(&NoteWrite { title: Some("sizes".to_owned()), ..NoteWrite::content(NOTE.to_owned()) })
        .expect("a note");
    data
}

fn contains(haystack: &[u8], needle: &str) -> bool {
    haystack.windows(needle.len()).any(|window| window == needle.as_bytes())
}

fn count(haystack: &[u8], needle: &str) -> usize {
    haystack.windows(needle.len()).filter(|window| *window == needle.as_bytes()).count()
}

/// Starts the app as kitty, waits for the questions and answers them with `positions`.
fn start_answering(data: &TempData, positions: &str) -> Session {
    let env = [("TERM", "xterm-kitty"), ("KITTY_WINDOW_ID", "1"), ("RAVEN_TUI_IMAGES", "auto")];
    let mut session = start_with(data, 100, 30, &env);
    session.wait_for_text("sizes");
    let deadline = Instant::now() + Duration::from_secs(20);
    while !contains(&session.raw(), "\x1b[c") {
        assert!(Instant::now() < deadline, "never asked");
        std::thread::sleep(Duration::from_millis(10));
    }
    let raw = session.raw();
    // The question, as the protocol's documentation has it: CPR, `w=2` space, CPR, `s=2` space, CPR.
    assert!(
        contains(&raw, "\x1b[6n\x1b]66;w=2; \x07\x1b[6n\x1b]66;s=2; \x07\x1b[6n"),
        "the text-sizing question"
    );
    session.send(&format!("\x1b_Gi=31;OK\x1b\\{positions}{CELL}{DA1}"));
    // The answers are taken once the app remembers them (`state.json`); a key sent before that
    // could arrive in the same read as the answers on a loaded machine.
    let state = data.path().join("state.json");
    let deadline = Instant::now() + Duration::from_secs(20);
    while !std::fs::read_to_string(&state).unwrap_or_default().contains("textSizing") {
        assert!(Instant::now() < deadline, "the answers were never remembered");
        std::thread::sleep(Duration::from_millis(20));
    }
    std::thread::sleep(Duration::from_millis(100));
    session
}

/// Enter on the list, until the note is open. On a loaded machine an Enter sent right after the
/// answers is now and then not seen (the probe's reader hands the keyboard back to the input
/// thread around then); the list is unchanged, so a second Enter is the same key.
fn open_note(session: &mut Session) {
    for _ in 0..3 {
        session.send(keys::ENTER);
        let deadline = Instant::now() + Duration::from_secs(3);
        while Instant::now() < deadline {
            if session.screen().contains("body line") {
                return;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        if !session.screen().contains("NORMAL  1/1") {
            break;
        }
    }
    session.wait_for_text("body line");
}

fn settle() {
    std::thread::sleep(Duration::from_millis(250));
}

#[cfg(unix)]
#[test]
fn a_terminal_that_sizes_text_gets_sized_headings_and_the_cursor_follows_them() {
    let data = seed();
    // Moved two cells for `w=2` and two more for `s=2`: it sizes text.
    let mut session = start_answering(&data, "\x1b[1;1R\x1b[1;3R\x1b[1;5R");
    let mark = session.raw().len();
    open_note(&mut session);
    settle();
    let raw = session.raw()[mark..].to_vec();
    // The cursor is on the first line (revealed: `# Title`): every character three times the size.
    for c in ["#", "T", "i", "t", "l", "e"] {
        assert!(contains(&raw, &format!("\x1b]66;s=3;{c}\x07")), "`{c}` of `# Title` at three times");
    }
    for c in ["S", "u", "b"] {
        assert!(contains(&raw, &format!("\x1b]66;s=2;{c}\x07")), "`{c}` of `## Sub` at twice");
    }
    assert!(
        !contains(&raw, "s=2;S\x07\x1b]66;s=2;m") && !contains(&raw, "66;s=2;m"),
        "`### Small` is not sized"
    );
    assert!(!contains(&raw, "66;s=1;"), "the base size is never sent");
    // The screen as an emulator without the protocol keeps it: `body line` sits below the
    // headings' rows — 3 + the rule for `#`, 2 for `##`, 1 for `###`.
    let screen = session.screen();
    let lines: Vec<&str> = screen.lines().collect();
    let body = lines.iter().position(|line| line.contains("body line")).expect("the body");
    let small = lines.iter().position(|line| line.contains("Small")).expect("### Small, plain");
    assert_eq!(body, small + 1, "{screen}");
    let x = lines[body].find("body").expect("the body's column") as u16;
    let top = (small - 6) as u16;
    // Normal mode on `# Title`, at its start: the cursor on `#`'s first cell; `w` to `T`, which
    // is the third character (two after `# `): six cells right.
    session.send("gg0");
    settle();
    assert_eq!(session.cursor(), (top, x), "on `#`");
    session.send("w");
    settle();
    assert_eq!(session.cursor(), (top, x + 6), "on `T`, three cells a character");
    session.send("l");
    settle();
    assert_eq!(session.cursor(), (top, x + 9), "on `i`");
    // `j` onto `## Sub` (below the three rows and the rule): two cells a character.
    session.send("j0w");
    settle();
    assert_eq!(session.cursor(), (top + 4, x + 6), "on `S` of `## Sub` (`##` and the blank: six cells)");
    // Typing in a heading: the new character is drawn at the heading's size, and the cursor is
    // after it.
    let mark = session.raw().len();
    session.send("iZ");
    settle();
    assert!(contains(&session.raw()[mark..], "\x1b]66;s=2;Z\x07"), "the typed `Z` at twice");
    assert_eq!(session.cursor(), (top + 4, x + 8), "after `## Z`");
    session.send(keys::ESC);
    settle();
    session.send("u");
    settle();
    // The answer is kept for this terminal, so the next launch asks nothing.
    let state = std::fs::read_to_string(data.path().join("state.json")).expect("state.json");
    assert!(state.contains("\"textSizing\": true"), "{state}");
    session.send(":qa\r");
    assert_eq!(session.wait_exit(), 0);
    let mut again = start_with(
        &data,
        100,
        30,
        &[("TERM", "xterm-kitty"), ("KITTY_WINDOW_ID", "1"), ("RAVEN_TUI_IMAGES", "auto")],
    );
    again.wait_for_text("sizes");
    again.send(keys::ENTER);
    again.wait_for_text("body line");
    settle();
    let raw = again.raw();
    assert!(!contains(&raw, "\x1b[6n"), "nothing is asked again");
    assert!(contains(&raw, "\x1b]66;s=3;T\x07"), "sized from the kept answer");
    again.send(":qa\r");
    assert_eq!(again.wait_exit(), 0);
}

#[cfg(unix)]
#[test]
fn a_terminal_that_does_not_size_text_gets_no_multicells() {
    let data = seed();
    // The three reports agree: neither part of the protocol is known.
    let mut session = start_answering(&data, "\x1b[1;1R\x1b[1;1R\x1b[1;1R");
    let mark = session.raw().len();
    open_note(&mut session);
    settle();
    let raw = session.raw()[mark..].to_vec();
    assert_eq!(count(&raw, "\x1b]66;"), 0, "no multicell");
    // Each heading takes one row: the body is three rows (and `#`'s rule) below the first.
    let screen = session.screen();
    let lines: Vec<&str> = screen.lines().collect();
    let title =
        lines.iter().position(|line| line.contains("# Title") || line.contains("Title")).expect("title");
    let body = lines.iter().position(|line| line.contains("body line")).expect("the body");
    assert_eq!(body, title + 4, "{screen}");
    session.send(":qa\r");
    assert_eq!(session.wait_exit(), 0);
}
