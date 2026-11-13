//! `desktop/e2e/note-select-all.spec.ts`: select all stays inside the current note, including
//! after a selection in the sidebar.

use crossterm::event::KeyCode;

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
}
