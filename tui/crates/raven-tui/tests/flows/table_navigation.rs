//! `desktop/e2e/table-navigation.spec.ts` and its matrix `tests/tableNavigation.ts` (E14): how
//! the caret gets into, around and out of a table, with keys and with the mouse, and what the
//! note holds afterwards. Pixels of the desktop's gaps are rows here.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_tui::app::AUTOSAVE_MS;

use super::tables::{cell, click_cell, focused, table_rows};
use crate::support::Harness;

const TABLE: &str = "| Header | Second |\n| --- | --- |\n| alpha | bravo |\n| charlie | delta |";
const TITLE: &str = "Table navigation";
/// The matrix's one-pixel picture, 80 px wide.
const IMAGE: &str = "![pixel|80](data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=)";

fn open(doc: &str) -> Harness {
    let mut harness = Harness::with_notes(120, 40, &[(TITLE, doc)]);
    harness.open(TITLE);
    assert!(table_rows(&mut harness) >= 3, "the table is drawn as a grid");
    harness
}

/// What the store holds once the autosave has run.
fn content(harness: &mut Harness) -> String {
    harness.advance(AUTOSAVE_MS);
    harness.stored(TITLE).expect("the note is stored")
}

/// A click `gap` rows under the note's last row, 20 cells into the text.
fn click_below(harness: &mut Harness, gap: u16) {
    let area = harness.text_area();
    let rows = harness.editor_rows().len() as u16;
    harness.click(area.x + 20, (area.y + rows - 1 + gap).min(area.bottom() - 1));
}

/// A click on the first cell of the line showing exactly `text`.
fn click_line(harness: &mut Harness, text: &str) {
    let area = harness.text_area();
    let row = harness
        .editor_rows()
        .iter()
        .position(|row| row == text)
        .unwrap_or_else(|| panic!("{text:?} is on screen"));
    harness.click(area.x + 1, area.y + row as u16);
}

#[test]
fn clicking_below_a_final_table_creates_an_editable_line() {
    // The bottom border, the blank under it, a note that is only a table, far below.
    for (prefix, gap) in [("before\n\n", 0), ("before\n\n", 2), ("", 2), ("before\n\n", 16)] {
        let doc = format!("{prefix}{TABLE}");
        let mut harness = open(&doc);
        click_below(&mut harness, gap);
        assert_eq!(harness.app.focus, raven_tui::screens::NOTE);
        harness.type_text("paragraph");
        assert_eq!(content(&mut harness), format!("{doc}\nparagraph"), "{prefix:?} {gap}");
        assert_eq!(table_rows(&mut harness), 3);
    }
}

#[test]
fn clicking_below_a_final_table_commits_the_cell_before_placing_the_new_text() {
    let doc = format!("before\n\n{TABLE}");
    let mut harness = open(&doc);
    click_cell(&mut harness, 2, 1);
    harness.key(KeyCode::End);
    harness.type_text(" edited");
    click_below(&mut harness, 2);
    harness.type_text("paragraph");
    assert_eq!(content(&mut harness), format!("{}\nparagraph", doc.replace("delta", "delta edited")));
}

#[test]
fn clicking_below_a_table_reuses_existing_trailing_text_or_lines() {
    for suffix in ["\n", "\n\n", "\n\nafter"] {
        let doc = format!("before\n\n{TABLE}{suffix}");
        let mut harness = open(&doc);
        click_below(&mut harness, 6);
        harness.type_text("paragraph");
        assert_eq!(content(&mut harness), format!("{doc}paragraph"), "{suffix:?}");
    }
}

#[test]
fn clicking_another_cell_after_editing_retains_the_clicked_cell_and_saves_both_edits() {
    let mut harness = open(&format!("before\n\n{TABLE}\n\nafter"));
    click_cell(&mut harness, 1, 0);
    harness.key(KeyCode::End);
    harness.type_text(" one");
    click_cell(&mut harness, 1, 1);
    assert_eq!(focused(&mut harness), Some((1, 1)));
    harness.key(KeyCode::End);
    harness.type_text(" two");
    click_line(&mut harness, "after");
    harness.key(KeyCode::End);
    harness.type_text(" three");
    assert_eq!(
        content(&mut harness),
        format!(
            "before\n\n{}\n\nafter three",
            TABLE.replace("alpha", "alpha one").replace("bravo", "bravo two")
        )
    );
}

#[test]
fn an_arrow_leaves_the_table_for_surrounding_text() {
    for (key, at, text) in [
        (KeyCode::Up, (0, 0), "before"),
        (KeyCode::Down, (2, 0), "after"),
        (KeyCode::Left, (0, 0), "before"),
        (KeyCode::Right, (2, 1), "after"),
    ] {
        let doc = format!("before\n{TABLE}\nafter");
        let mut harness = open(&doc);
        click_cell(&mut harness, at.0, at.1);
        harness.key(if key == KeyCode::Left { KeyCode::Home } else { KeyCode::End });
        harness.key(key);
        assert_eq!(focused(&mut harness), None, "{key:?}");
        harness.key(KeyCode::End);
        harness.type_text(" edited");
        assert_eq!(content(&mut harness), doc.replace(text, &format!("{text} edited")), "{key:?}");
    }
}

#[test]
fn an_arrow_enters_the_table_from_surrounding_text() {
    for (key, text, target) in [(KeyCode::Down, "before", (0, 0)), (KeyCode::Up, "after", (2, 0))] {
        let mut harness = open(&format!("before\n{TABLE}\nafter"));
        click_line(&mut harness, text);
        harness.key(KeyCode::Home);
        harness.key(key);
        assert_eq!(focused(&mut harness), Some(target), "{key:?}");
    }
}

#[test]
fn right_enters_the_next_cell_at_its_start_and_left_the_previous_cell_at_its_end() {
    let mut harness = open(&format!("before\n\n{TABLE}\n\nafter"));
    click_cell(&mut harness, 1, 0);
    harness.key(KeyCode::End);
    harness.key(KeyCode::Right);
    assert_eq!(focused(&mut harness), Some((1, 1)));
    harness.type_text("X");
    harness.key(KeyCode::Home);
    harness.key(KeyCode::Left);
    assert_eq!(focused(&mut harness), Some((1, 0)));
    harness.type_text("Y");
    click_line(&mut harness, "after");
    assert_eq!(
        content(&mut harness),
        format!("before\n\n{}\n\nafter", TABLE.replace("alpha", "alphaY").replace("bravo", "Xbravo"))
    );
}

#[test]
fn a_key_can_leave_a_table_only_note_without_changing_the_table() {
    for (key, before) in
        [(KeyCode::Up, true), (KeyCode::Down, false), (KeyCode::BackTab, true), (KeyCode::Esc, false)]
    {
        let mut harness = open(TABLE);
        if before {
            click_cell(&mut harness, 0, 0);
        } else {
            click_cell(&mut harness, 2, 0);
        }
        if key == KeyCode::BackTab {
            harness.chord(key, KeyModifiers::SHIFT);
        } else {
            harness.key(key);
        }
        assert_eq!(focused(&mut harness), None, "{key:?}");
        harness.type_text("paragraph");
        let expected = if before { format!("paragraph\n{TABLE}") } else { format!("{TABLE}\nparagraph") };
        assert_eq!(content(&mut harness), expected, "{key:?}");
        assert_eq!(table_rows(&mut harness), 3);
    }
}

#[test]
fn clicks_in_formatted_text_place_the_source_caret_at_the_clicked_character() {
    let doc = format!("before\n\n{}\n\nafter", TABLE.replace("alpha", "**alphabet** and a \\| b"));
    let mut harness = open(&doc);
    // The fourth letter of the bold word.
    let (x, y) = cell(&mut harness, 1, 0);
    harness.click(x + 3, y);
    harness.type_text("X");
    click_line(&mut harness, "after");
    assert_eq!(content(&mut harness), doc.replace("alphabet", "alpXhabet"));
}

#[test]
fn up_and_down_traverse_wrapped_text_inside_a_cell_before_changing_rows() {
    let long = "one two three four five six seven eight nine ten ".repeat(6);
    let mut harness = open(&format!("before\n\n{}\n\nafter", TABLE.replace("alpha", long.trim())));
    click_cell(&mut harness, 1, 0);
    harness.key(KeyCode::Home);
    harness.key(KeyCode::Down);
    assert_eq!(focused(&mut harness), Some((1, 0)));
    harness.key(KeyCode::End);
    harness.key(KeyCode::Up);
    assert_eq!(focused(&mut harness), Some((1, 0)));
    harness.key(KeyCode::End);
    harness.key(KeyCode::Down);
    assert_eq!(focused(&mut harness), Some((2, 0)));
    harness.key(KeyCode::Up);
    assert_eq!(focused(&mut harness), Some((1, 0)));
    // Coming from below lands on the last wrapped row, so one Down leaves again.
    harness.key(KeyCode::Down);
    assert_eq!(focused(&mut harness), Some((2, 0)));
}

#[test]
fn selection_and_modified_arrow_keys_stay_within_a_cell() {
    let mut harness = open(&format!("before\n\n{TABLE}\n\nafter"));
    click_cell(&mut harness, 1, 0);
    harness.key(KeyCode::Home);
    harness.chord(KeyCode::End, KeyModifiers::SHIFT);
    assert_eq!(harness.selected().as_deref(), Some("alpha"));
    harness.key(KeyCode::Right);
    assert_eq!(focused(&mut harness), Some((1, 0)));
    // The ends of the note are the ends of the cell while it is edited.
    harness.chord(KeyCode::Home, KeyModifiers::CONTROL);
    assert_eq!(focused(&mut harness), Some((1, 0)));
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    assert_eq!(focused(&mut harness), Some((1, 0)));
    harness.chord(KeyCode::Up, KeyModifiers::SHIFT);
    harness.chord(KeyCode::Left, KeyModifiers::SHIFT);
    assert_eq!(harness.selected().as_deref(), Some("alpha"));
    harness.ctrl('a');
    assert_eq!(harness.selected().as_deref(), Some("alpha"));
    assert_eq!(focused(&mut harness), Some((1, 0)));
}

#[test]
fn clicks_and_arrows_work_through_text_tables_and_text() {
    for layout in ["text-table-text", "image-text-table-image-text", "table-text-table"] {
        let doc = match layout {
            "text-table-text" => format!("before\n\n{TABLE}\n\nafter\nlast"),
            "image-text-table-image-text" => {
                format!("{IMAGE}\n\nbefore\n\n{TABLE}\n\n{IMAGE}\n\nafter\nlast")
            }
            _ => format!("{TABLE}\n\nbefore\n\n{TABLE}\n\nafter\nlast"),
        };
        let mut harness = open(&doc);
        if layout.contains("image") {
            // Both embeds are there: the first shows its source (the caret starts on it), the
            // second its card, each with rows kept for the picture. The first one's preview
            // opens (Alt-o on its line) and Esc closes it.
            let screen = harness.screen();
            assert!(screen.contains("![pixel|80](") && screen.contains("▣ pixel"), "{screen}");
            harness.app.set_focus(raven_tui::screens::NOTE);
            harness.alt('o');
            assert_eq!(harness.app.full_screen, Some(raven_tui::screens::ATTACH_VIEWER));
            harness.key(KeyCode::Esc);
            assert_eq!(harness.app.full_screen, None);
        }
        for text in ["after", "before", "last"] {
            click_line(&mut harness, text);
            harness.key(KeyCode::Home);
            harness.type_text("X");
            assert!(harness.editor_rows().contains(&format!("X{text}")), "{layout}: {text}");
        }
        click_line(&mut harness, "Xafter");
        harness.key(KeyCode::Home);
        harness.key(KeyCode::Down);
        harness.type_text("Y");
        assert_eq!(
            content(&mut harness),
            doc.replace("after", "Xafter").replace("before", "Xbefore").replace("last", "YXlast"),
            "{layout}"
        );
    }
}

#[test]
fn clicking_text_after_a_tall_edited_cell_uses_the_clicked_line_and_character() {
    let doc = format!("before words\n\n{TABLE}\n\nafter words\nlast words");
    let mut harness = open(&doc);
    click_cell(&mut harness, 1, 0);
    harness.key(KeyCode::End);
    let extra = " long text".repeat(45);
    harness.type_text(&extra);
    assert_eq!(focused(&mut harness), Some((1, 0)));
    let area = harness.text_area();
    let row = harness.editor_rows().iter().position(|row| row == "after words").expect("on screen");
    harness.click(area.x + 3, area.y + row as u16);
    harness.type_text("X");
    assert_eq!(
        content(&mut harness),
        doc.replace("alpha", &format!("alpha{extra}")).replace("after words", "aftXer words")
    );
    click_line(&mut harness, "before words");
    harness.key(KeyCode::Home);
    harness.type_text("Y");
    assert!(harness.editor_rows().contains(&"Ybefore words".to_owned()));
}

#[test]
fn empty_cells_and_row_boundaries_remain_editable_in_both_directions() {
    let table = "| A | B |\n| --- | --- |\n|  |  |\n| C | D |";
    let mut harness = open(&format!("before\n\n{table}\n\nafter"));
    click_cell(&mut harness, 1, 0);
    assert_eq!(focused(&mut harness), Some((1, 0)));
    harness.key(KeyCode::Right);
    assert_eq!(focused(&mut harness), Some((1, 1)));
    harness.type_text("empty");
    harness.key(KeyCode::End);
    harness.key(KeyCode::Right);
    assert_eq!(focused(&mut harness), Some((2, 0)));
    harness.type_text("X");
    harness.key(KeyCode::Home);
    harness.key(KeyCode::Left);
    assert_eq!(focused(&mut harness), Some((1, 1)));
    harness.type_text("Y");
    // Shift-Enter is a line break inside the cell.
    harness.chord(KeyCode::Enter, KeyModifiers::SHIFT);
    harness.type_text("line");
    click_line(&mut harness, "after");
    assert_eq!(
        content(&mut harness),
        format!(
            "before\n\n{}\n\nafter",
            table.replace("|  |  |", "|  | emptyY<br>line |").replace("| C |", "| XC |")
        )
    );
}
