//! `desktop/e2e/wrapped-line-cursor.spec.ts` (WAB-224): the pointer can place the caret on a
//! soft-wrapped row — a click beside the row, in the pane's margin, resolves to the nearest
//! position on that row.

use crossterm::event::{KeyCode, KeyModifiers};

use crate::support::Harness;

/// The caret's cell on screen.
fn caret_cell(harness: &mut Harness) -> (u16, u16) {
    let position = harness.cursor().expect("the caret is shown");
    (position.x, position.y)
}

fn paragraph() -> String {
    (0..45).map(|n| format!("wab224w{n}")).collect::<Vec<_>>().join(" ")
}

fn check(mode_source: bool) {
    let mut harness = Harness::new(120, 40);
    harness.type_text("+");
    if mode_source {
        harness.alt('e');
    }
    let paragraph = paragraph();
    let text = format!("Intro line\n\n{paragraph}\n\nLast line.");
    harness.type_text(&text);
    harness.advance(1000);
    assert_eq!(harness.stored("new note (1)").as_deref(), Some(text.as_str()));

    let area = harness.text_area();
    let (first_x, first_y) = harness.cell_of("wab224w0 ");
    assert_eq!(first_x, area.x);
    // The rows the paragraph wraps to: each starts with a word of it.
    let rows: Vec<String> =
        harness.editor_rows().into_iter().filter(|row| row.starts_with("wab224w")).collect();
    assert!(rows.len() >= 3, "the paragraph really wraps: {rows:?}");
    let paragraph_start = text.find(&paragraph).expect("the paragraph");
    let margin = 3; // outside the text column, inside the pane

    let intro_y = harness.cell_of("Intro line").1;
    let mut row_start = paragraph_start;
    for (index, row) in rows.iter().enumerate() {
        let y = first_y + index as u16;
        let row_end = row_start + row.chars().count();
        if index > 0 {
            // Park the caret on the first line so a click that does nothing would show.
            harness.click(area.x + 4, intro_y);
            harness.click(area.right() + margin, y);
            // The end of that row, and the caret is drawn on that row (not at the start of the next).
            let expected_end =
                if index + 1 < rows.len() { row_end } else { paragraph_start + paragraph.len() };
            assert_eq!(harness.caret(), expected_end, "row {}: click after its end", index + 1);
            assert_eq!(
                caret_cell(&mut harness).1,
                y,
                "row {}: the caret stays on the clicked row",
                index + 1
            );

            harness.click(area.x + 4, intro_y);
            harness.click(area.x - margin, y);
            assert_eq!(harness.caret(), row_start, "row {}: click before its start", index + 1);
            assert_eq!(caret_cell(&mut harness), (area.x, y));
        }
        row_start = row_end;
    }

    // Typing after a margin click edits the clicked row, and it persists.
    let end_of_second = paragraph_start + rows[0].chars().count() + rows[1].chars().count();
    harness.click(area.right() + margin, first_y + 1);
    harness.type_text("X");
    let expected = format!("{}X{}", &text[..end_of_second], &text[end_of_second..]);
    assert_eq!(harness.text(), expected);
    harness.advance(1000);
    assert_eq!(harness.stored("new note (1)").as_deref(), Some(expected.as_str()));
}

#[test]
fn clicking_beside_a_soft_wrapped_row_puts_the_cursor_on_that_row() {
    check(false);
}

#[test]
fn the_same_in_source_mode() {
    check(true);
}

#[test]
fn up_and_down_move_by_visual_row_through_rendered_lines_and_keep_the_column() {
    // E15, with live preview on: the lines above and below the caret are rendered.
    let text = format!("# Heading\n\n**bold start** {}\n\n- item with `code` and a tail\nlast", paragraph());
    // 102 columns: the ribbon (phase 5) takes three, and the pane keeps the width this
    // paragraph's wrapping was written for.
    let mut harness = Harness::with_notes(102, 40, &[("wrap", &text)]);
    harness.open("wrap");
    let area = harness.text_area();
    // From the last line, column 10, straight up to the top and back.
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.key(KeyCode::Home);
    for _ in 0..3 {
        harness.key(KeyCode::Right);
    }
    let mut cells = vec![caret_cell(&mut harness)];
    loop {
        let before = harness.caret();
        harness.key(KeyCode::Up);
        if harness.caret() == before || harness.caret() == 0 {
            break;
        }
        cells.push(caret_cell(&mut harness));
    }
    // One row up per press: no row is skipped and none is visited twice — except the rule
    // under the heading, which the caret passes over.
    for pair in cells.windows(2) {
        let step = pair[0].1 - pair[1].1;
        assert!(step == 1 || step == 2, "{cells:?}");
    }
    // The column holds wherever the row has text that far. The exceptions: the two blank lines,
    // the row where the caret enters the paragraph (showing its source re-wraps it under the
    // caret, which stays on its character), and the heading (the caret lands on the character
    // that was drawn in that column, two cells further right once the `# ` shows).
    let kept = cells.iter().filter(|(x, _)| *x == area.x + 3).count();
    assert_eq!(kept, cells.len() - 4, "the caret keeps its column: {cells:?}");
    assert!(cells.len() >= 8, "{cells:?}");
}
