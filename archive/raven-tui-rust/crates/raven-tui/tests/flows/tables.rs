//! Tables on the vim editor page (v2 §2, phase V5; `desktop/e2e/tables.spec.ts`, E14, before
//! it): a table is drawn as a grid; with the cursor anywhere in it the whole table is markdown
//! source (vim-table-mode), edited with vim's keys; Tab / Shift-Tab move between cells in Insert
//! mode and Tab on the last cell adds a row; when Insert mode ends the columns are padded
//! again. A right click (or `:table` in a cell) has the row and column operations.

use crossterm::event::{KeyCode, MouseButton, MouseEventKind};
use raven_tui::app::AUTOSAVE_MS;

use crate::support::Harness;

/// The screen cell where cell `row:column` of the note's first table starts while it is drawn
/// as a grid (the desktop's `[data-cell="row:column"]`; row 0 is the header).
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

/// The cell the vim cursor is in: `(row, column)` of the table's source, the separator not
/// counted; `None` outside a table.
pub(super) fn cursor_cell(harness: &Harness) -> Option<(usize, usize)> {
    let open = harness.app.note.as_ref().expect("a note is open");
    let rope = open.editor.rope();
    let at = harness.app.vim.engine.cursor_offset(&open.editor);
    let line = rope.char_to_line(at);
    let text = |l: usize| rope.line(l).to_string().trim_end_matches('\n').to_owned();
    if !text(line).trim_start().starts_with('|') {
        return None;
    }
    let mut first = line;
    while first > 0 && text(first - 1).trim_start().starts_with('|') {
        first -= 1;
    }
    let row = line - first;
    let row = match row {
        0 => 0,
        1 => return None,
        n => n - 1,
    };
    let source = text(line);
    let col_bytes: usize = source.chars().take(at - rope.line_to_char(line)).map(char::len_utf8).sum();
    let ranges = raven_core::tables::cell_ranges(&source);
    let column = ranges.iter().rposition(|range| range.start <= col_bytes).unwrap_or(0);
    Some((row, column))
}

/// How many rows of cells are drawn as a grid (the desktop's `tr` count, for one-row cells).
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

const GRID: [&str; 9] = [
    "intro",
    "",
    "┌──────┬───────┐",
    "│ Name │ Value │",
    "├──────┼───────┤",
    "│ bold │ plain │",
    "└──────┴───────┘",
    "",
    "outro",
];

#[test]
fn a_table_is_a_grid_until_the_cursor_enters_it_then_all_of_it_is_source() {
    let table = "| Name | Value |\n| --- | --- |\n| **bold** | plain |";
    let mut harness = Harness::with_notes(120, 40, &[("TZ Table", &format!("intro\n\n{table}\n\noutro"))]);
    harness.open("TZ Table");
    // A grid, and `**bold**` is drawn bold.
    assert_eq!(harness.editor_rows(), GRID);
    let (x, y) = cell(&mut harness, 1, 0);
    assert!(harness.style_at(x, y).add_modifier.contains(ratatui::style::Modifier::BOLD));
    // `j` onto the header row: the whole table is source, not one cell (§2).
    harness.vim("jj");
    assert_eq!(cursor_cell(&harness), Some((0, 0)));
    assert_eq!(
        harness.editor_rows()[2..5],
        ["| Name | Value |".to_owned(), "| --- | --- |".to_owned(), "| **bold** | plain |".to_owned()]
    );
    // `jjj` again leaves it: a grid once more (the separator is a line `j` walks over).
    harness.vim("jjj");
    assert_eq!(cursor_cell(&harness), None);
    assert_eq!(harness.editor_rows(), GRID);
    // A click on a grid cell puts the cursor in that cell's source.
    click_cell(&mut harness, 1, 1);
    assert_eq!(cursor_cell(&harness), Some((1, 1)));
    assert_eq!(harness.mode(), "NORMAL");
}

#[test]
fn insert_mode_tabs_between_cells_adds_a_row_at_the_end_and_esc_aligns_the_columns() {
    let table = "| Name | Value |\n| --- | --- |\n| **bold** | plain |";
    let mut harness = Harness::with_notes(120, 40, &[("TZ Table", &format!("intro\n\n{table}\n\noutro"))]);
    harness.open("TZ Table");
    click_cell(&mut harness, 1, 1);
    // `e` to the end of "plain", `a`: append in the cell.
    harness.vim("ea text");
    harness.key(KeyCode::Tab);
    assert_eq!(cursor_cell(&harness), Some((2, 0)), "Tab on the last cell adds a row and lands in it");
    harness.type_text("added");
    harness.key(KeyCode::BackTab);
    assert_eq!(cursor_cell(&harness), Some((1, 1)));
    harness.key(KeyCode::Tab);
    harness.key(KeyCode::Tab);
    assert_eq!(cursor_cell(&harness), Some((2, 1)));
    harness.vim("<Esc>");
    assert_eq!(
        stored(&mut harness),
        "intro\n\n| Name     | Value      |\n| -------- | ---------- |\n| **bold** | plain text |\n| added    |            |\n\noutro",
        "aligned when Insert mode ends"
    );
    // The whole edit, row and alignment included, is one undo step.
    harness.vim("u");
    assert_eq!(stored(&mut harness), format!("intro\n\n{table}\n\noutro"));
}

#[test]
fn a_right_click_or_colon_table_runs_the_row_and_column_operations() {
    let table = "| Name | Value |\n| --- | --- |\n| **bold** | plain |";
    let mut harness = Harness::with_notes(120, 40, &[("TZ Table", &format!("intro\n\n{table}\n\noutro"))]);
    harness.open("TZ Table");
    right_click(&mut harness, 0, 1);
    assert_eq!(cursor_cell(&harness), Some((0, 1)), "the cursor goes into the clicked cell");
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
    assert_eq!(
        stored(&mut harness),
        "intro\n\n| Name | Value |  |\n| --- | --- | --- |\n| **bold** | plain |  |\n\noutro"
    );
    // `:table` with the cursor in a cell: the same operations, by name.
    harness.vim("jj");
    harness.ex("table align right");
    assert!(stored(&mut harness).contains("---:"), "{}", stored(&mut harness));
    harness.ex("table");
    assert!(harness.flat().contains("table: insert row above"), "{}", harness.flat());
    // Outside a table it says so.
    harness.vim("gg");
    harness.ex("table delete row");
    assert!(harness.flat().contains("the cursor is not in a table"), "{}", harness.flat());
    // Leaving the table draws the grid again, three columns wide.
    assert_eq!(harness.editor_rows()[3].matches('│').count(), 4);
    assert_eq!(table_rows(&mut harness), 2);
}

#[test]
fn raw_shows_every_table_as_source() {
    let table = "| Name | Value |\n| --- | --- |\n| **bold** | plain |";
    let mut harness = Harness::with_notes(120, 40, &[("TZ Table", &format!("intro\n\n{table}\n\noutro"))]);
    harness.open("TZ Table");
    harness.ex("set raw");
    assert_eq!(harness.app.note.as_ref().unwrap().editor.mode(), raven_core::editor::Mode::Source);
    assert!(harness.editor_rows().contains(&"| --- | --- |".to_owned()));
    harness.ex("set noraw");
    assert_eq!(harness.editor_rows(), GRID);
}
