//! `desktop/e2e/explorer.spec.ts`, the part phase 1 covers: the flat list, `+` and ⌘N.

use crossterm::event::{KeyCode, MouseEventKind};
use raven_tui::screens::{EXPLORER, NOTE};

use crate::support::Harness;

#[test]
fn a_flat_list_most_recently_edited_first() {
    let mut harness = Harness::with_notes(120, 40, &[("oldest", ""), ("middle", ""), ("newest", "")]);
    assert_eq!(harness.titles(), ["newest", "middle", "oldest"]);

    // Editing a note moves it to the top once it is saved.
    harness.open("oldest");
    harness.type_text("edited");
    harness.advance(1000);
    assert_eq!(harness.titles(), ["oldest", "newest", "middle"]);
    // The keyboard stays on the note it was on: the first row under the "today" heading (X5).
    assert_eq!(harness.app.explorer.selected, 1);
}

#[test]
fn new_notes_take_the_next_default_title() {
    let mut harness = Harness::new(120, 40);
    harness.key(KeyCode::Char('+'));
    harness.ctrl('n');
    harness.ctrl('n');
    assert_eq!(harness.titles(), ["new note (3)", "new note (2)", "new note (1)"]);
    // The new note is open, focused and selected in the list.
    assert_eq!(harness.app.focus, NOTE);
    assert_eq!(harness.app.note.as_ref().map(|open| open.title.as_str()), Some("new note (3)"));
    assert_eq!(
        harness.app.listed(harness.app.explorer.selected).map(|note| note.title.as_str()),
        Some("new note (3)")
    );
}

#[test]
fn the_keyboard_walks_the_list_and_enter_opens() {
    let mut harness = Harness::with_notes(120, 40, &[("c", "third"), ("b", "second"), ("a", "first")]);
    assert_eq!(harness.app.focus, EXPLORER);
    // The list starts on its first note, under the date heading.
    assert_eq!(harness.app.explorer.selected, 1);
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Down);
    assert_eq!(harness.app.explorer.selected, 3, "the selection stops at the last note");
    harness.key(KeyCode::Up);
    harness.key(KeyCode::Enter);
    assert_eq!(harness.text(), "second");
    assert_eq!(harness.app.focus, NOTE);

    // F6 goes back to the list; the open note stays open.
    harness.key(KeyCode::F(6));
    assert_eq!(harness.app.focus, EXPLORER);
    harness.key(KeyCode::Home);
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Right);
    assert_eq!(harness.text(), "first");
}

#[test]
fn the_pointer_opens_notes_and_presses_plus() {
    let mut harness = Harness::with_notes(120, 40, &[("b", "second"), ("a", "first")]);
    let screen = harness.screen();
    let pane = harness.app.layout().explorer.expect("the explorer is shown");
    let row = screen.lines().position(|line| line.trim() == "b").expect("b is listed") as u16;
    harness.click(pane.x + 4, row);
    assert_eq!(harness.text(), "second");

    // The strip's "+" is the explorer's last button.
    harness.click(pane.right() - 2, 0);
    assert_eq!(harness.titles()[0], "new note (1)");
    assert_eq!(harness.text(), "");
}

#[test]
fn the_wheel_scrolls_the_list_without_moving_the_selection() {
    let titles: Vec<String> = (1..=60).map(|n| format!("note {n:02}")).collect();
    let notes: Vec<(&str, &str)> = titles.iter().map(|title| (title.as_str(), "")).collect();
    let mut harness = Harness::with_notes(80, 24, &notes);
    assert!(harness.screen().contains("note 60"));
    let pane = harness.app.layout().explorer.expect("the explorer is shown");
    harness.mouse(MouseEventKind::ScrollDown, pane.x + 4, 5);
    harness.mouse(MouseEventKind::ScrollDown, pane.x + 4, 5);
    let screen = harness.screen();
    assert!(!screen.contains("note 60"), "{screen}");
    assert_eq!(harness.app.explorer.selected, 1);
    // Scrolling stops at the end of the list.
    for _ in 0..40 {
        harness.mouse(MouseEventKind::ScrollDown, pane.x + 4, 5);
    }
    let screen = harness.screen();
    // 21 rows of list: the header above them, the footer (name, settings, sync) below.
    assert!(
        screen.contains("note 01") && screen.contains("note 21") && !screen.contains("note 22"),
        "{screen}"
    );
    let footer: String =
        screen.lines().nth(23).unwrap_or_default().chars().skip(usize::from(pane.x)).collect();
    assert!(footer.starts_with(" raven ⚙"), "{screen}");
    // The keyboard brings the selection back into view.
    harness.key(KeyCode::Down);
    assert!(harness.screen().contains("note 59"));
}

#[test]
fn the_explorer_can_be_hidden_and_a_narrow_terminal_hides_it() {
    let mut harness = Harness::with_notes(120, 40, &[("a", "first")]);
    harness.open("a");
    assert!(harness.app.layout().explorer.is_some());
    harness.ctrl('\\');
    assert!(harness.app.layout().explorer.is_none());
    // The ribbon stays; the note takes the explorer's columns.
    assert_eq!(harness.app.layout().note.x, harness.app.layout().ribbon.map_or(0, |ribbon| ribbon.width));
    harness.ctrl('\\');
    assert!(harness.app.layout().explorer.is_some());
    assert_eq!(harness.app.focus, EXPLORER);

    harness.resize(40, 20);
    assert!(harness.app.layout().explorer.is_none());
    assert_eq!(harness.app.focus, NOTE, "the focus cannot stay on a screen that is not shown");
    assert!(harness.screen().contains("first"));
    harness.resize(120, 40);
    assert!(harness.app.layout().explorer.is_some());
}
