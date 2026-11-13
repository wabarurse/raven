//! `desktop/e2e/note-select-all.spec.ts`: select all stays inside the current note, including
//! after a selection in the sidebar.

use crossterm::event::KeyCode;
use raven_tui::screens::FIND;

use crate::support::Harness;

#[test]
fn select_all_stays_inside_the_current_note() {
    let body = "first\nSecond line\nFinal line";
    let mut harness = Harness::with_notes(120, 40, &[("untouched", "other text"), ("current", body)]);
    harness.open("current");
    harness.ctrl('a');
    let editor = &harness.app.note.as_ref().expect("a note is open").editor;
    assert_eq!(editor.selected_text().as_deref(), Some(body));
    harness.ctrl('c');
    assert_eq!(harness.copied, [body]);

    // With the list focused the chord does nothing to the note.
    harness.key(KeyCode::F(6));
    harness.key(KeyCode::Down);
    harness.ctrl('a');
    harness.type_text("x");
    assert_eq!(harness.text(), body);

    // Back in the note, typing replaces the selection; the other note is untouched.
    harness.key(KeyCode::F(6));
    harness.ctrl('a');
    harness.type_text("replaced");
    assert_eq!(harness.text(), "replaced");
    harness.advance(1000);
    assert_eq!(harness.stored("current").as_deref(), Some("replaced"));
    assert_eq!(harness.stored("untouched").as_deref(), Some("other text"));
    harness.ctrl('z');
    assert_eq!(harness.text(), body);

    // The find field keeps its own select-all: Ctrl-A there selects the query, not the note.
    harness.ctrl('f');
    assert_eq!(harness.app.focus, FIND);
    harness.type_text("Second");
    let in_note = harness.app.note.as_ref().expect("a note is open").editor.selection();
    harness.ctrl('a');
    assert!(harness.app.note.as_ref().expect("a note is open").find_selected);
    let editor = &harness.app.note.as_ref().expect("a note is open").editor;
    assert_eq!(editor.selection(), in_note, "the note's selection is not touched");
    harness.type_text("Final");
    let editor = &harness.app.note.as_ref().expect("a note is open").editor;
    assert_eq!(editor.find_query(), Some("Final"));
    assert_eq!(harness.text(), body);
}

#[test]
fn select_all_in_live_preview_shows_the_whole_note_as_source() {
    let body = "# Title\n\n- [ ] task\n**bold**";
    let mut harness = Harness::with_notes(120, 40, &[("styled", body)]);
    harness.open("styled");
    harness.ctrl('a');
    assert_eq!(harness.selected().as_deref(), Some(body));
    // Every line holds part of the selection, so every line shows its source (a task keeps its box).
    assert_eq!(harness.editor_rows(), ["# Title", "─", "", "- ☐ task", "**bold**"]);
    harness.type_text("x");
    assert_eq!(harness.text(), "x");
}
