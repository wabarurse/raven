//! `desktop/e2e/spotlight.spec.ts` (S4): ⌘K / ⌥Space open the spotlight; arrows and Enter open
//! a note. Handwritten notes join its list in phase 9.

use crossterm::event::{KeyCode, KeyModifiers, MouseButton, MouseEventKind};
use raven_tui::screens::{EXPLORER, NOTE, POPUP};
use raven_tui::shell::Popup;

use crate::support::Harness;

const NOTES: &[(&str, &str)] = &[("Spot alpha", "a"), ("Spot beta", "b"), ("Other", "c")];

fn results(harness: &Harness) -> Vec<String> {
    match &harness.app.shell.popup {
        Some(Popup::Spotlight(palette)) => palette.results.iter().map(|entry| entry.title.clone()).collect(),
        _ => panic!("the spotlight is not open"),
    }
}

#[test]
fn ctrl_k_opens_the_spotlight_and_arrows_and_enter_open_a_note() {
    let mut harness = Harness::with_notes(120, 40, NOTES);
    assert_eq!(harness.app.focus, EXPLORER);
    harness.ctrl('k');
    assert_eq!(harness.app.focus, POPUP);
    let screen = harness.screen();
    assert!(screen.contains("search notes and handwritten notes..."), "{screen}");
    assert!(screen.contains("↑↓ to navigate") && screen.contains("esc to close"), "{screen}");
    assert_eq!(results(&harness).len(), 3);

    harness.type_text("spot");
    let found = results(&harness);
    assert_eq!(found.len(), 2, "{found:?}");
    assert!(harness.screen().contains("note"), "each row says what it is");
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Enter);
    assert!(harness.app.shell.popup.is_none());
    assert_eq!(harness.app.note.as_ref().map(|open| open.title.clone()), Some(found[1].clone()));
    assert_eq!(harness.app.focus, NOTE);
    assert_eq!(harness.tabs(), [found[1].clone()]);
}

#[test]
fn the_same_key_closes_it_and_inside_the_editor_ctrl_k_stays_link() {
    let mut harness = Harness::with_notes(120, 40, NOTES);
    harness.ctrl('k');
    harness.ctrl('k');
    assert!(harness.app.shell.popup.is_none());
    assert_eq!(harness.app.focus, EXPLORER);

    harness.open("Other");
    harness.ctrl('k');
    assert!(harness.app.shell.popup.is_none(), "Ctrl-K is the link command in the editor");
    assert_ne!(harness.text(), "c");
    // Alt-Space is the spotlight everywhere.
    harness.chord(KeyCode::Char(' '), KeyModifiers::ALT);
    assert!(matches!(harness.app.shell.popup, Some(Popup::Spotlight(_))));
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, NOTE);
}

#[test]
fn no_matches_says_so_and_enter_then_does_nothing() {
    let mut harness = Harness::with_notes(120, 40, NOTES);
    harness.ctrl('k');
    harness.type_text("zzz");
    assert!(harness.screen().contains("no matches"));
    harness.key(KeyCode::Enter);
    assert!(matches!(harness.app.shell.popup, Some(Popup::Spotlight(_))));
    harness.key(KeyCode::Backspace);
    harness.key(KeyCode::Backspace);
    harness.key(KeyCode::Backspace);
    assert_eq!(results(&harness).len(), 3);
}

#[test]
fn the_pointer_opens_a_result_and_a_press_outside_closes_the_popup() {
    let mut harness = Harness::with_notes(120, 40, NOTES);
    harness.ctrl('k');
    // The list has the title too; the popup's row is the one drawn over the note pane.
    let pane = harness.app.layout().note;
    let (x, y) = harness.cell_in(pane, "Spot beta");
    harness.click(x, y);
    assert_eq!(harness.app.note.as_ref().map(|open| open.title.as_str()), Some("Spot beta"));

    harness.chord(KeyCode::Char(' '), KeyModifiers::ALT);
    harness.mouse(MouseEventKind::Down(MouseButton::Left), 1, 38);
    assert!(harness.app.shell.popup.is_none());
    assert_eq!(harness.app.note.as_ref().map(|open| open.title.as_str()), Some("Spot beta"));
}
