//! Room under the text on the real binary (owner 2026-11-16: "when editing the note at the
//! bottom of the page, i need more room at the bottom"): typing on the last line of a long note
//! leaves `scrolloff` (5) empty rows between it and the status row, `G` does the same, and the
//! wheel scrolls past the end until the last line is about halfway up.

use raven_store::{NoteWrite, Store};
use raven_testkit::TempData;
use raven_testkit::pty::Session;

use crate::{Keys, keys, start_with};

const ROWS: u16 = 30;

fn seed(data: &TempData) {
    let mut store = Store::open(&data.db_path()).expect("the store opens");
    let text: String = (1..=120).map(|n| format!("row {n}\n")).collect::<String>().trim_end().to_owned();
    store
        .create_note(&NoteWrite { title: Some("long".to_owned()), ..NoteWrite::content(text) })
        .expect("a note");
}

/// The screen row showing `text` (trimmed), and how many empty rows follow it before the next
/// row that has anything on it (the status row).
fn room_under(screen: &str, text: &str) -> Option<(usize, usize)> {
    let lines: Vec<&str> = screen.lines().collect();
    let at = lines.iter().position(|line| line.trim() == text)?;
    let empty = lines[at + 1..].iter().take_while(|line| line.trim().is_empty()).count();
    Some((at, empty))
}

fn wait_room(session: &Session, text: &str, mode: &str) -> (usize, usize) {
    session.wait_for(text, |screen| room_under(screen, text).is_some() && screen.contains(mode));
    std::thread::sleep(std::time::Duration::from_millis(100));
    let screen = session.screen();
    room_under(&screen, text).unwrap_or_else(|| panic!("{text} not on screen:\n{screen}"))
}

#[cfg(unix)]
#[test]
fn the_last_line_keeps_room_under_it_while_typing_and_the_wheel_scrolls_past_the_end() {
    let data = TempData::new();
    seed(&data);
    let mut session = start_with(&data, 90, ROWS, &[]);
    session.wait_for_text("1 note");
    session.send(keys::ENTER);
    session.wait_for_text("NORMAL  ln 1, col 1");
    // `G`: the last line with 5 empty rows under it.
    session.send("G");
    let (_, empty) = wait_room(&session, "row 120", "NORMAL  ln 120");
    assert_eq!(empty, 5, "{}", session.screen());
    // Typing at its end, then new lines: always 5 empty rows under the line being typed.
    session.send("A and more");
    let (_, empty) = wait_room(&session, "row 120 and more", "INSERT");
    assert_eq!(empty, 5, "{}", session.screen());
    for n in 1..=8 {
        session.send(&format!("\rtyped {n}"));
        let (_, empty) = wait_room(&session, &format!("typed {n}"), "INSERT");
        assert_eq!(empty, 5, "typed {n}:\n{}", session.screen());
    }
    std::thread::sleep(std::time::Duration::from_millis(80));
    session.send(keys::ESC);
    session.wait_for_text("NORMAL  ln 128");
    // The wheel down at the end: past it, 3 lines a notch, until the last line is halfway up.
    let (start, _) = wait_room(&session, "typed 8", "NORMAL");
    session.send("\x1b[<65;20;10M");
    let (moved, _) = {
        let want = start - 3;
        session.wait_for("a notch", |screen| room_under(screen, "typed 8").is_some_and(|(at, _)| at == want));
        wait_room(&session, "typed 8", "NORMAL")
    };
    assert_eq!(moved, start - 3);
    for _ in 0..10 {
        session.send("\x1b[<65;20;10M");
    }
    std::thread::sleep(std::time::Duration::from_millis(300));
    let screen = session.screen();
    let (at, empty) = room_under(&screen, "typed 8").expect("the last line stays on screen");
    assert!(empty >= 10 && at < usize::from(ROWS) / 2 + 3 && at > 3, "halfway up: row {at}\n{screen}");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}
