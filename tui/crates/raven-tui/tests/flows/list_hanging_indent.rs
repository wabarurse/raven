//! `desktop/e2e/list-hanging-indent.spec.ts` (WAB-229, WAB-241): Enter continues a nested bullet
//! at the same indentation; wrapped rows of a list item start under its text; the marker is
//! drawn where its source is.

use crossterm::event::{KeyCode, KeyModifiers};

use crate::support::Harness;

const LONG: &str = "the quick brown fox jumps over the lazy dog and keeps running across the field until the sun goes down behind the hills";

/// The screen rows of the item holding `token`: the column its text starts at on the first row,
/// and the column every following (soft-wrapped) row starts at.
fn wrapped_rows(harness: &mut Harness, token: &str) -> (u16, Vec<u16>) {
    let (text_left, first) = harness.cell_of(token);
    let area = harness.text_area();
    let screen = harness.screen();
    let lines: Vec<&str> = screen.lines().collect();
    let mut lefts = Vec::new();
    // The rows of this item run until the next row that holds another item's token.
    for (y, line) in lines.iter().enumerate().skip(usize::from(first) + 1) {
        let row: String = line.chars().skip(usize::from(area.x)).collect();
        if row.trim().is_empty()
            || ["first-", "nested-", "task-", "ordered-", "plain-"].iter().any(|t| row.contains(t))
        {
            break;
        }
        let indent = row.chars().take_while(|c| *c == ' ').count() as u16;
        let _ = y;
        lefts.push(area.x + indent);
    }
    (text_left, lefts)
}

#[test]
fn enter_continues_a_nested_bullet_at_the_same_indentation() {
    let mut harness = Harness::new(120, 40);
    harness.type_text("+");
    harness.type_text("- outer tok");
    harness.key(KeyCode::Enter);
    harness.key(KeyCode::Tab);
    harness.type_text("nested one");
    harness.key(KeyCode::Enter);
    harness.type_text("nested two");
    harness.key(KeyCode::Enter);
    harness.key(KeyCode::Tab);
    harness.type_text("deeper");
    harness.key(KeyCode::Enter);
    harness.type_text("deeper two");
    // Bullets are drawn on the lines the caret is not on; Tab nests by four spaces (WAB-227).
    assert_eq!(
        harness.editor_rows(),
        ["• outer tok", "    ◦ nested one", "    ◦ nested two", "        • deeper", "        - deeper two"]
    );
    harness.advance(1000);
    assert_eq!(
        harness.stored("new note (1)").as_deref(),
        Some("- outer tok\n    - nested one\n    - nested two\n        - deeper\n        - deeper two")
    );
}

#[test]
fn wrapped_rows_of_a_bullet_start_under_its_text_not_under_the_marker() {
    let mut harness = Harness::new(100, 60);
    harness.type_text("+");
    let lines = [
        format!("- first-x {LONG}"),
        format!("  - nested-x {LONG}"),
        format!("  - [ ] task-x {LONG}"),
        format!("1. ordered-x {LONG}"),
        format!("plain-x {LONG}"),
    ];
    // Enter continues the list markup; select that prefix back to the line start (Shift-Home
    // stops behind the indentation first) and type the raw line over it.
    for (index, line) in lines.iter().enumerate() {
        if index > 0 {
            harness.key(KeyCode::Enter);
            harness.chord(KeyCode::Home, KeyModifiers::SHIFT);
            harness.chord(KeyCode::Home, KeyModifiers::SHIFT);
        }
        harness.type_text(line);
    }
    assert_eq!(harness.text(), lines.join("\n"));

    // The caret sits on the plain paragraph: every list line is rendered.
    let area = harness.text_area();
    for item in ["first-x", "nested-x", "task-x", "ordered-x"] {
        let (text_left, lefts) = wrapped_rows(&mut harness, item);
        assert!(!lefts.is_empty(), "{item} should soft-wrap");
        assert!(text_left > area.x, "{item}: the text starts after its marker");
        for left in &lefts {
            assert_eq!(*left, text_left, "{item}: a wrapped row starts at {left}, the text at {text_left}");
        }
    }
    // A wrapped paragraph that is not a list item keeps starting at the edge.
    let (plain_left, lefts) = wrapped_rows(&mut harness, "plain-x");
    assert!(!lefts.is_empty());
    assert_eq!(plain_left, area.x);
    assert!(lefts.iter().all(|left| *left == area.x));

    // Moving the caret onto the nested item swaps its bullet for the raw `- `; the wrapped rows
    // follow the text's new start.
    let (bullet_x, y) = harness.cell_of("◦ nested-x");
    let (before, _) = wrapped_rows(&mut harness, "nested-x");
    assert_eq!(before, bullet_x + 2);
    let (x, y) = (before, y);
    harness.click(x, y);
    assert!(harness.editor_rows().iter().any(|row| row.starts_with("  - nested-x ")));
    let (text_left, lefts) = wrapped_rows(&mut harness, "nested-x");
    assert_eq!(text_left, before, "the raw `- ` is as wide as the bullet and its blank");
    assert!(!lefts.is_empty() && lefts.iter().all(|left| *left == text_left));
    // On the task the raw prefix is wider than the box, and the rows follow it.
    let (rendered, _) = wrapped_rows(&mut harness, "task-x");
    let (x, y) = harness.cell_of("task-x");
    harness.click(x, y);
    let (revealed, lefts) = wrapped_rows(&mut harness, "task-x");
    assert_eq!(revealed, rendered + 2, "`- ☐ ` is two cells wider than `☐ `");
    assert!(!lefts.is_empty() && lefts.iter().all(|left| *left == revealed));

    // The markdown itself is untouched: a hanging indent is presentation only.
    harness.advance(1000);
    assert_eq!(harness.stored("new note (1)"), Some(lines.join("\n")));
}

#[test]
fn list_markers_are_drawn_where_their_source_is() {
    let text = format!("- bullet-x {LONG}\n    - nested-x short\n1. ordered-x {LONG}\nplain-x");
    let mut harness = Harness::with_notes(100, 40, &[("markers", &text)]);
    harness.open("markers");
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    let area = harness.text_area();
    // Each marker sits at its line's indentation from the edge of the text column — never left
    // of it — and its text one blank after it.
    for (marker, token, indent) in [("•", "bullet-x", 0), ("◦", "nested-x", 4), ("1.", "ordered-x", 0)] {
        let (marker_x, marker_y) = harness.cell_of(&format!("{marker} {token}"));
        let (text_x, text_y) = harness.cell_of(token);
        assert_eq!(marker_x, area.x + indent, "{token}: the marker starts at the line's indent");
        assert_eq!(text_x, marker_x + marker.chars().count() as u16 + 1);
        assert_eq!(marker_y, text_y);
    }
}
