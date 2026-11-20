//! `desktop/e2e/table-navigation.spec.ts` and its matrix `tests/tableNavigation.ts` (E14), with
//! the vim editor's keys (v2 §2, phase V5): how the cursor gets into, around and out of a table
//! with `j` / `k` and the mouse, and what the note holds afterwards. A table is source while
//! the cursor is in it and its columns are aligned again when Insert mode ends.

use raven_tui::app::AUTOSAVE_MS;

use super::tables::{click_cell, cursor_cell, table_rows};
use crate::support::Harness;

const TABLE: &str = "| Header | Second |\n| --- | --- |\n| alpha | bravo |\n| charlie | delta |";
const TITLE: &str = "Table navigation";

fn open(doc: &str) -> Harness {
    let mut harness = Harness::with_notes(120, 40, &[(TITLE, doc)]);
    harness.open(TITLE);
    harness
}

/// What the store holds once the autosave has run.
fn content(harness: &mut Harness) -> String {
    harness.advance(AUTOSAVE_MS);
    harness.stored(TITLE).expect("the note is stored")
}

/// `table` with its columns padded, as leaving Insert mode writes it.
fn aligned(table: &str) -> String {
    let found = raven_core::tables::find_markdown_tables(table).into_iter().next().expect("a table");
    raven_core::tables::aligned_table(&found)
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
    for (prefix, gap) in [("before\n\n", 0), ("before\n\n", 2), ("", 2), ("before\n\n", 16)] {
        let doc = format!("{prefix}{TABLE}");
        let mut harness = open(&doc);
        if !prefix.is_empty() {
            assert!(table_rows(&mut harness) >= 3, "the table is drawn as a grid");
        }
        click_below(&mut harness, gap);
        assert_eq!(harness.app.focus, raven_tui::screens::NOTE);
        if prefix.is_empty() {
            // A note that is only a table opens with the cursor in it (source): the click ends
            // on its last row, and `o` opens the line.
            assert_eq!(cursor_cell(&harness).map(|(row, _)| row), Some(2));
            harness.vim("oparagraph<Esc>");
        } else {
            assert_eq!(cursor_cell(&harness), None, "the cursor is on a new line under the table");
            harness.vim("Aparagraph<Esc>");
        }
        assert_eq!(content(&mut harness), format!("{doc}\nparagraph"), "{prefix:?} {gap}");
        assert_eq!(table_rows(&mut harness), 3, "the table is a grid again");
    }
}

#[test]
fn clicking_below_a_table_reaches_the_trailing_text() {
    for suffix in ["\n", "\n\n", "\n\nafter"] {
        let doc = format!("before\n\n{TABLE}{suffix}");
        let mut harness = open(&doc);
        click_below(&mut harness, 6);
        assert_eq!(cursor_cell(&harness), None);
        harness.vim("Aparagraph<Esc>");
        assert_eq!(content(&mut harness), format!("{doc}paragraph"), "{suffix:?}");
    }
}

#[test]
fn j_and_k_walk_text_the_table_and_text_again() {
    let mut harness = open(&format!("before\n\n{TABLE}\n\nafter"));
    harness.vim("jj");
    assert_eq!(cursor_cell(&harness), Some((0, 0)));
    assert!(harness.editor_rows().contains(&"| Header | Second |".to_owned()), "source while inside");
    harness.vim("jj");
    assert_eq!(cursor_cell(&harness), Some((1, 0)));
    harness.vim("f|w");
    assert_eq!(cursor_cell(&harness), Some((1, 1)), "`f|` and `w` walk the markdown");
    harness.vim("jjj");
    assert_eq!(cursor_cell(&harness), None);
    assert!(table_rows(&mut harness) >= 3, "a grid once the cursor has left");
    harness.vim("kk");
    assert_eq!(cursor_cell(&harness).map(|(row, _)| row), Some(2));
}

#[test]
fn edits_in_two_cells_and_the_text_after_are_all_saved_and_aligned() {
    let mut harness = open(&format!("before\n\n{TABLE}\n\nafter"));
    click_cell(&mut harness, 1, 0);
    harness.vim("ea one<Esc>");
    click_line(&mut harness, "after");
    click_cell(&mut harness, 1, 1);
    assert_eq!(cursor_cell(&harness), Some((1, 1)));
    harness.vim("ea two<Esc>");
    click_line(&mut harness, "after");
    harness.vim("A three<Esc>");
    let table = TABLE.replace("alpha", "alpha one").replace("bravo", "bravo two");
    assert_eq!(content(&mut harness), format!("before\n\n{}\n\nafter three", aligned(&table)));
}

#[test]
fn a_table_only_note_is_left_alone_by_keys_that_change_nothing() {
    let mut harness = open(TABLE);
    harness.vim("jjjkkk0$gg<Esc><Esc>");
    assert_eq!(content(&mut harness), TABLE, "moving through a table never rewrites it");
}

#[test]
fn clicks_in_formatted_cells_place_the_cursor_on_the_source() {
    let table = "| Name | Value |\n| --- | --- |\n| **bold** | `code` |";
    let mut harness = open(&format!("before\n\n{table}"));
    click_cell(&mut harness, 1, 1);
    assert_eq!(cursor_cell(&harness), Some((1, 1)));
    // An insert undone leaves the table as it was (alignment and all go with the step).
    harness.vim("ix<Esc>u");
    assert_eq!(content(&mut harness), format!("before\n\n{table}"));
}
