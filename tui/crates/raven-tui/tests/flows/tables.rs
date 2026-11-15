//! `desktop/e2e/tables.spec.ts` (E14): a table is drawn as a grid and edited in place. The cell
//! holding the caret shows its source, Tab / Enter walk the cells and add a row at the end, and
//! a right click opens the menu of row and column operations.

use crossterm::event::{KeyCode, KeyModifiers, MouseButton, MouseEventKind};
use raven_tui::app::AUTOSAVE_MS;

use crate::support::Harness;

/// The screen cell where cell `row:column` of the note's first table starts (the desktop's
/// `[data-cell="row:column"]`; row 0 is the header).
pub(super) fn cell(harness: &mut Harness, row: usize, column: usize) -> (u16, u16) {
    harness.draw();
    let area = harness.text_area();
    let editor = &mut harness.app.note.as_mut().expect("a note is open").editor;
    let view = editor.view();
    let mut lines: Vec<usize> = Vec::new();
    for (y, shown) in view.rows.iter().enumerate() {
        if shown.is_virtual() || shown.layout.cells.is_empty() || lines.last() == Some(&shown.line) {
            continue;
        }
        lines.push(shown.line);
        if lines.len() == row + 1 {
            return (area.x + shown.layout.cells[column].x, area.y + y as u16);
        }
    }
    panic!("row {row} of the table is not on screen");
}

pub(super) fn click_cell(harness: &mut Harness, row: usize, column: usize) {
    let (x, y) = cell(harness, row, column);
    harness.click(x, y);
}

/// The cell being edited.
pub(super) fn focused(harness: &mut Harness) -> Option<(usize, usize)> {
    harness.app.note.as_mut().expect("a note is open").editor.table_cell()
}

/// How many rows of cells are on screen (the desktop's `tr` count, for one-row cells).
pub(super) fn table_rows(harness: &mut Harness) -> usize {
    harness.editor_rows().iter().filter(|row| row.starts_with('│')).count()
}

fn right_click(harness: &mut Harness, row: usize, column: usize) {
    let (x, y) = cell(harness, row, column);
    harness.mouse(MouseEventKind::Down(MouseButton::Right), x, y);
    harness.mouse(MouseEventKind::Up(MouseButton::Right), x, y);
}

/// The right-clicked cell's operations (`:table …`), ` (off)` after one that cannot be chosen.
fn menu_items(harness: &Harness) -> Vec<String> {
    let Some(menu) = harness.app.note.as_ref().and_then(|open| open.table_menu.as_ref()) else {
        return Vec::new();
    };
    menu.items.iter().map(|(label, on)| format!("{label}{}", if *on { "" } else { " (off)" })).collect()
}

/// Finishes the `:table ` line a right click opened.
fn choose(harness: &mut Harness, action: &str) {
    assert_eq!(harness.app.focus, raven_tui::screens::COMMAND_ROW);
    for c in action.chars() {
        harness.key(KeyCode::Char(c));
    }
    harness.key(KeyCode::Enter);
}

fn stored(harness: &mut Harness) -> String {
    harness.advance(AUTOSAVE_MS);
    harness.stored("TZ Table").expect("the note is stored")
}

#[test]
fn a_table_is_edited_in_place() {
    let table = "| Name | Value |\n| --- | --- |\n| **bold** | plain |";
    let mut harness = Harness::with_notes(120, 40, &[("TZ Table", &format!("intro\n\n{table}\n\noutro"))]);
    harness.open("TZ Table");
    // A grid and nothing else: no toolbar under it, and `**bold**` is drawn bold.
    assert_eq!(
        harness.editor_rows(),
        [
            "intro",
            "",
            "┌──────┬───────┐",
            "│ Name │ Value │",
            "├──────┼───────┤",
            "│ bold │ plain │",
            "└──────┴───────┘",
            "",
            "outro"
        ]
    );
    let (x, y) = cell(&mut harness, 1, 0);
    assert!(harness.style_at(x, y).add_modifier.contains(ratatui::style::Modifier::BOLD));
    let (x, y) = cell(&mut harness, 0, 0);
    assert!(harness.style_at(x, y).add_modifier.contains(ratatui::style::Modifier::BOLD), "the header");

    // Click a cell: it is edited where it stands.
    click_cell(&mut harness, 1, 1);
    assert_eq!(focused(&mut harness), Some((1, 1)));
    harness.key(KeyCode::End);
    harness.type_text(" text");
    // Tab on the last cell adds a row and lands in it.
    harness.key(KeyCode::Tab);
    assert_eq!(focused(&mut harness), Some((2, 0)));
    harness.type_text("added");
    harness.key(KeyCode::Esc);
    assert_eq!(focused(&mut harness), None);
    assert_eq!(
        stored(&mut harness),
        "intro\n\n| Name | Value |\n| --- | --- |\n| **bold** | plain text |\n| added |  |\n\noutro"
    );

    // The focused cell shows its source; Enter moves down a row; Shift-Tab moves back.
    click_cell(&mut harness, 1, 0);
    assert!(harness.editor_rows()[5].starts_with("│ **bold** │"));
    harness.key(KeyCode::Enter);
    assert_eq!(focused(&mut harness), Some((2, 0)));
    harness.chord(KeyCode::BackTab, KeyModifiers::SHIFT);
    assert_eq!(focused(&mut harness), Some((1, 1)));
    harness.key(KeyCode::Esc);
    assert!(harness.editor_rows()[5].starts_with("│ bold "));

    // Right click on a header cell: the row and column operations.
    right_click(&mut harness, 0, 1);
    assert_eq!(
        menu_items(&harness),
        [
            "insert row above (off)",
            "insert row below",
            "delete row (off)",
            "move row up (off)",
            "move row down (off)",
            "insert column left",
            "insert column right",
            "delete column",
            "move column left",
            "move column right (off)",
            "align left (off)",
            "align center",
            "align right",
        ]
    );
    choose(&mut harness, "insert column right");
    assert_eq!(harness.editor_rows()[3].matches('│').count(), 4, "three columns");
    assert_eq!(
        stored(&mut harness),
        "intro\n\n| Name | Value |  |\n| --- | --- | --- |\n| **bold** | plain text |  |\n| added |  |  |\n\noutro"
    );
    right_click(&mut harness, 2, 0);
    assert!(menu_items(&harness).contains(&"delete row".to_owned()));
    choose(&mut harness, "delete row");
    assert_eq!(table_rows(&mut harness), 2);
    right_click(&mut harness, 1, 1);
    assert!(menu_items(&harness).contains(&"align right".to_owned()));
    choose(&mut harness, "align right");
    assert_eq!(
        stored(&mut harness),
        "intro\n\n| Name | Value |  |\n| --- | ---: | --- |\n| **bold** | plain text |  |\n\noutro"
    );
    // The column is drawn against its right edge.
    harness.key(KeyCode::Esc);
    assert_eq!(harness.editor_rows()[3], "│ Name │      Value │     │");

    // Reading view draws the same table, read only; source mode shows the markdown.
    harness.alt('e');
    harness.alt('e');
    assert_eq!(harness.app.note.as_ref().unwrap().editor.mode(), raven_core::editor::Mode::Reading);
    assert_eq!(harness.editor_rows()[5], "│ bold │ plain text │     │");
    click_cell(&mut harness, 1, 0);
    harness.type_text("x");
    assert_eq!(focused(&mut harness), None);
    harness.alt('e');
    harness.alt('e');
    assert_eq!(harness.app.note.as_ref().unwrap().editor.mode(), raven_core::editor::Mode::Source);
    assert!(harness.editor_rows().contains(&"| --- | ---: | --- |".to_owned()));
    harness.alt('e');
    harness.alt('e');
    assert_eq!(harness.editor_rows()[3].matches('│').count(), 4);
    assert_eq!(
        stored(&mut harness),
        "intro\n\n| Name | Value |  |\n| --- | ---: | --- |\n| **bold** | plain text |  |\n\noutro"
    );
}
