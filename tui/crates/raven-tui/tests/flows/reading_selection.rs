//! `desktop/e2e/reading-selection.spec.ts`: reading view is for reading and copying — dragging
//! across text selects it and the selection is painted.

use crossterm::event::KeyCode;
use raven_core::editor::Mode;

use crate::support::Harness;

#[test]
fn dragging_across_text_in_reading_view_shows_the_selection() {
    let sentence = "Highlight this sentence while reading.";
    let text = format!("{sentence}\n\nSecond paragraph.");
    let mut harness = Harness::with_notes(120, 40, &[("TZ Read Select", &text)]);
    harness.open("TZ Read Select");
    harness.run_command("note.toggle_reading");
    assert_eq!(harness.app.note.as_ref().expect("open").editor.mode(), Mode::Reading);
    assert!(harness.screen().contains("reading"));
    // Not editable: typing changes nothing and there is no caret.
    harness.type_text("typed");
    harness.key(KeyCode::Backspace);
    assert_eq!(harness.text(), text);
    assert_eq!(harness.cursor(), None);

    let (x, y) = harness.cell_of(sentence);
    let unselected = harness.style_at(x + 3, y).bg;
    harness.drag((x, y), (x + sentence.len() as u16, y));
    assert_eq!(harness.selected().as_deref(), Some(sentence));
    // The selection is painted, and only on what was dragged over.
    let selection = harness.app.theme.selection;
    assert_ne!(unselected, Some(selection));
    assert_eq!(harness.style_at(x, y).bg, Some(selection));
    assert_eq!(harness.style_at(x + sentence.len() as u16 - 1, y).bg, Some(selection));
    let (other_x, other_y) = harness.cell_of("Second paragraph.");
    assert_ne!(harness.style_at(other_x, other_y).bg, Some(selection));
    // And it can be copied.
    harness.ctrl('c');
    assert_eq!(harness.copied, [sentence]);
    assert_eq!(harness.text(), text);
}

#[test]
fn a_selection_made_while_reading_covers_rendered_text_and_copies_its_markdown() {
    let text = "# Heading\n\nSome **bold** words and a [link](https://x.y).\n\n- [x] done";
    let mut harness = Harness::with_notes(120, 40, &[("styled", text)]);
    harness.open("styled");
    harness.run_command("note.toggle_reading");
    assert!(harness.editor_rows().contains(&"Some bold words and a link.".to_owned()));
    let (x, y) = harness.cell_of("bold");
    harness.drag((x, y), (x + 10, y));
    // Selecting does not reveal the source: the line is still drawn rendered.
    assert!(harness.editor_rows().contains(&"Some bold words and a link.".to_owned()));
    assert_eq!(harness.selected().as_deref(), Some("bold** words"));
    let selection = harness.app.theme.selection;
    assert_eq!(harness.style_at(x, y).bg, Some(selection));
    assert_eq!(harness.style_at(x + 9, y).bg, Some(selection));
    assert_ne!(harness.style_at(x + 10, y).bg, Some(selection));
    // Ctrl-A selects the note here too, and Ctrl-E returns to live preview with the text intact.
    harness.ctrl('a');
    assert_eq!(harness.selected().as_deref(), Some(text));
    harness.run_command("note.toggle_reading");
    assert_eq!(harness.app.note.as_ref().expect("open").editor.mode(), Mode::Live);
    assert_eq!(harness.text(), text);
}
