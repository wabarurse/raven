//! Tables edited in place (E14): the scenarios of `tests/tableNavigation.ts` and
//! `desktop/e2e/tables.spec.ts` on the editor core, and what the grid looks like.

use super::*;

const TABLE: &str = "| Header | Second |\n| --- | --- |\n| alpha | bravo |\n| charlie | delta |";

struct Fixture {
    e: Editor,
    now: u64,
}

fn open(doc: &str) -> Fixture {
    let mut e = Editor::new(doc);
    e.set_viewport(60, 30);
    Fixture { e, now: 0 }
}

impl Fixture {
    fn rows(&mut self) -> Vec<String> {
        self.e.view().rows.iter().map(ViewRow::text).collect()
    }
    fn act(&mut self, action: Action) -> Outcome {
        self.now += 1000;
        self.e.apply(action, self.now)
    }
    fn key(&mut self, motion: Motion) {
        self.act(Action::Move(motion, false));
    }
    fn type_text(&mut self, text: &str) {
        for c in text.chars() {
            self.act(Action::Insert(c));
        }
    }
    fn content(&self) -> String {
        self.e.text()
    }
    /// The screen cell where cell `row:column` of table `nth` starts.
    fn cell_at(&mut self, nth: usize, row: usize, column: usize) -> (u16, u16) {
        let block = self.e.table_blocks()[nth];
        let line = if row == 0 { block.first } else { block.first + row + 1 };
        let view = self.e.view();
        let y = view
            .rows
            .iter()
            .position(|shown| shown.line == line && !shown.is_virtual())
            .unwrap_or_else(|| panic!("row {row} of the table is on screen"));
        (view.rows[y].layout.cells[column].x, y as u16)
    }
    fn click_cell(&mut self, row: usize, column: usize) {
        let (x, y) = self.cell_at(0, row, column);
        self.act(Action::Click { x, y, count: 1, extend: false });
    }
    /// The cell being edited, as the desktop's `data-cell`.
    fn focused(&mut self) -> Option<(usize, usize)> {
        let (cell, block) = self.e.editing_cell()?;
        Some((if cell.line == block.first { 0 } else { cell.line - block.first - 1 }, cell.index))
    }
    fn click_line(&mut self, text: &str) {
        let y =
            self.rows().iter().position(|row| row == text).unwrap_or_else(|| panic!("{text:?} is on screen"));
        self.act(Action::Click { x: 1, y: y as u16, count: 1, extend: false });
    }
    /// A click `gap` rows under the last row of the note.
    fn click_below(&mut self, gap: u16) {
        let y = self.rows().len() as u16 - 1 + gap;
        self.act(Action::Click { x: 20, y, count: 1, extend: false });
    }
}

#[test]
fn a_table_is_drawn_as_a_grid_and_the_carets_cell_shows_its_source() {
    let mut f = open(&format!("before\n\n{}\n\nafter", TABLE.replace("alpha", "**alpha**")));
    assert_eq!(
        f.rows(),
        [
            "before",
            "",
            "┌─────────┬────────┐",
            "│ Header  │ Second │",
            "├─────────┼────────┤",
            "│ alpha   │ bravo  │",
            "│ charlie │ delta  │",
            "└─────────┴────────┘",
            "",
            "after",
        ]
    );
    // The header is bold, and so is what `**` marks.
    let view = f.e.view();
    assert!(view.rows[3].segs().iter().all(|seg| seg.face.has(Face::BOLD)));
    assert!(view.rows[5].segs()[0].face.has(Face::BOLD));
    assert!(!view.rows[5].segs()[1].face.has(Face::BOLD));
    f.click_cell(1, 0);
    assert_eq!(f.focused(), Some((1, 0)));
    // The cell is as wide as its source and the caret's cell behind it; the rest stays rendered.
    assert_eq!(
        f.rows()[2..8],
        [
            "┌───────────┬────────┐",
            "│ Header    │ Second │",
            "├───────────┼────────┤",
            "│ **alpha** │ bravo  │",
            "│ charlie   │ delta  │",
            "└───────────┴────────┘",
        ]
    );
    // The caret is at the character that was clicked: before the `a`, behind the `**`.
    assert_eq!(f.e.view().cursor, Some((4, 5)));
    f.key(Motion::LineEnd);
    assert_eq!(f.e.view().cursor, Some((11, 5)));
}

#[test]
fn the_other_modes_and_a_selection_across_cells() {
    let doc = format!("before\n\n{TABLE}\n\nafter");
    let mut f = open(&doc);
    f.e.set_mode(Mode::Source);
    assert_eq!(f.rows(), doc.split('\n').collect::<Vec<_>>());
    f.e.set_mode(Mode::Reading);
    assert_eq!(f.rows()[2], "┌─────────┬────────┐");
    assert_eq!(f.rows()[5], "│ alpha   │ bravo  │");
    // Reading: a click in a cell edits nothing and shows no source.
    let (x, y) = f.cell_at(0, 1, 0);
    f.act(Action::Click { x, y, count: 1, extend: false });
    f.type_text("x");
    assert_eq!(f.content(), doc);
    assert_eq!(f.focused(), None);
    f.e.set_mode(Mode::Live);
    // A selection that leaves its cell shows the table as source, like any other block.
    f.e.set_selection(Selection { anchor: 0, head: doc.find("alpha").unwrap() });
    assert_eq!(f.rows(), doc.split('\n').collect::<Vec<_>>());
    f.e.set_selection(Selection::caret(0));
    assert_eq!(f.rows()[2], "┌─────────┬────────┐");
}

#[test]
fn alignment_breaks_wrapping_and_short_rows() {
    let doc = "| Left | Mid | Right |\n| :--- | :---: | ---: |\n| a | b | c |\n| one<br>two | x |\n\nend";
    let mut f = open(doc);
    f.e.set_selection(Selection::caret(doc.len()));
    assert_eq!(
        f.rows()[..7],
        [
            "┌──────┬─────┬───────┐",
            "│ Left │ Mid │ Right │",
            "├──────┼─────┼───────┤",
            "│ a    │  b  │     c │",
            "│ one  │  x  │       │",
            "│ two  │     │       │",
            "└──────┴─────┴───────┘",
        ]
    );
    // A table wider than the text area has its widest columns cut down and their text wrapped.
    let long = "one two three four five six seven eight nine ten";
    let mut f = open(&format!("{}\n\nend", TABLE.replace("alpha", long)));
    f.e.set_viewport(30, 30);
    f.e.set_selection(Selection::caret(f.e.len_chars()));
    let rows = f.rows();
    assert!(rows.iter().all(|row| unicode_width::UnicodeWidthStr::width(row.as_str()) <= 29), "{rows:#?}");
    assert_eq!(rows[0], "┌──────────────────┬────────┐");
    assert_eq!(rows[3], "│ one two three    │ bravo  │");
    assert_eq!(rows[4], "│ four five six    │        │");
    assert_eq!(rows[5], "│ seven eight nine │        │");
    assert_eq!(rows[6], "│ ten              │        │");
}

#[test]
fn tables_in_code_blocks_and_lines_without_a_separator_are_text() {
    let mut f = open("```\n| a | b |\n| --- | --- |\n```\n\n| a | b |\nnot a table\n\nend");
    f.e.set_selection(Selection::caret(f.e.len_chars()));
    assert!(f.rows().iter().all(|row| !row.contains('│')), "{:#?}", f.rows());
}

// --- desktop/e2e/tables.spec.ts ---------------------------------------------------------------

#[test]
fn tables_spec_edit_in_place_walk_cells_and_the_menu() {
    let mut f = open("intro\n\n| Name | Value |\n| --- | --- |\n| **bold** | plain |\n\noutro");
    f.e.set_selection(Selection::caret(0));
    assert_eq!(f.rows()[5], "│ bold │ plain │");
    // Click a cell: it shows its source and is edited where it stands.
    f.click_cell(1, 1);
    assert_eq!(f.focused(), Some((1, 1)));
    f.key(Motion::LineEnd);
    f.type_text(" text");
    // Tab on the last cell adds a row and lands in it.
    f.act(Action::Indent);
    assert_eq!(f.focused(), Some((2, 0)));
    f.type_text("added");
    f.act(Action::ExitCodeBlock);
    assert_eq!(f.focused(), None);
    assert_eq!(
        f.content(),
        "intro\n\n| Name | Value |\n| --- | --- |\n| **bold** | plain text |\n| added |  |\n\noutro"
    );
    // The focused cell shows source; Enter moves down a row; Shift-Tab moves back.
    f.click_cell(1, 0);
    assert_eq!(f.rows()[5], "│ **bold** │ plain text │");
    f.act(Action::Newline);
    assert_eq!(f.focused(), Some((2, 0)));
    f.act(Action::Outdent);
    assert_eq!(f.focused(), Some((1, 1)));
    f.act(Action::ExitCodeBlock);
    assert_eq!(f.rows()[5], "│ bold  │ plain text │");

    // Right click on a header cell: the row and column operations.
    let menu = |f: &mut Fixture, row, column| {
        let (x, y) = f.cell_at(0, row, column);
        f.e.table_menu_at(x, y).expect("a menu on the cell")
    };
    let run = |f: &mut Fixture, menu: &TableMenu, name: &str| {
        let item = menu.items.iter().position(|(text, _)| *text == name).expect("the item");
        f.now += 1000;
        assert!(f.e.table_menu_run(menu, item, f.now), "{name} changes the note");
    };
    let shown = |menu: &TableMenu| -> Vec<String> {
        menu.items.iter().map(|(text, on)| format!("{text}{}", if *on { "" } else { " (off)" })).collect()
    };
    let header = menu(&mut f, 0, 1);
    assert_eq!(
        shown(&header),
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
    run(&mut f, &header, "insert column right");
    assert_eq!(
        f.content(),
        "intro\n\n| Name | Value |  |\n| --- | --- | --- |\n| **bold** | plain text |  |\n| added |  |  |\n\noutro"
    );
    let row = menu(&mut f, 2, 0);
    assert!(shown(&row).contains(&"delete row".to_owned()));
    run(&mut f, &row, "delete row");
    let cell = menu(&mut f, 1, 1);
    run(&mut f, &cell, "align right");
    assert_eq!(
        f.content(),
        "intro\n\n| Name | Value |  |\n| --- | ---: | --- |\n| **bold** | plain text |  |\n\noutro"
    );
    f.act(Action::ExitCodeBlock);
    assert_eq!(f.rows()[5], "│ bold │ plain text │     │");
    f.e.set_mode(Mode::Reading);
    assert_eq!(f.rows()[5], "│ bold │ plain text │     │");
    f.e.set_mode(Mode::Source);
    assert_eq!(f.rows()[3], "| --- | ---: | --- |");
    // Each structural edit was one undo step.
    f.e.set_mode(Mode::Live);
    f.act(Action::Undo);
    assert!(f.content().contains("| --- | --- | --- |"));
}

// --- tests/tableNavigation.ts ------------------------------------------------------------------

#[test]
fn clicking_below_a_final_table_creates_an_editable_line() {
    for (prefix, gap) in [("before\n\n", 0), ("before\n\n", 1), ("", 3), ("before\n\n", 12)] {
        let doc = format!("{prefix}{TABLE}");
        let mut f = open(&doc);
        f.click_below(gap);
        f.type_text("paragraph");
        assert_eq!(f.content(), format!("{doc}\nparagraph"), "{prefix:?} {gap}");
        assert_eq!(f.rows().iter().filter(|row| row.starts_with('│')).count(), 3);
    }
}

#[test]
fn clicking_below_a_final_table_keeps_the_cells_edit() {
    let doc = format!("before\n\n{TABLE}");
    let mut f = open(&doc);
    f.click_cell(2, 1);
    f.key(Motion::LineEnd);
    f.type_text(" edited");
    f.click_below(3);
    f.type_text("paragraph");
    assert_eq!(f.content(), format!("{}\nparagraph", doc.replace("delta", "delta edited")));
}

#[test]
fn clicking_below_a_table_reuses_trailing_text_or_lines() {
    for suffix in ["\n", "\n\n", "\n\nafter"] {
        let doc = format!("before\n\n{TABLE}{suffix}");
        let mut f = open(&doc);
        f.click_below(6);
        f.type_text("paragraph");
        assert_eq!(f.content(), format!("{doc}paragraph"), "{suffix:?}");
    }
}

#[test]
fn clicking_another_cell_after_editing_keeps_both_edits() {
    let mut f = open(&format!("before\n\n{TABLE}\n\nafter"));
    f.click_cell(1, 0);
    f.key(Motion::LineEnd);
    f.type_text(" one");
    f.click_cell(1, 1);
    assert_eq!(f.focused(), Some((1, 1)));
    f.key(Motion::LineEnd);
    f.type_text(" two");
    f.click_line("after");
    f.key(Motion::LineEnd);
    f.type_text(" three");
    assert_eq!(
        f.content(),
        format!(
            "before\n\n{}\n\nafter three",
            TABLE.replace("alpha", "alpha one").replace("bravo", "bravo two")
        )
    );
}

#[test]
fn the_arrows_leave_the_table_for_the_text_around_it() {
    for (motion, at, text) in [
        (Motion::Up, (0, 0), "before"),
        (Motion::Down, (2, 0), "after"),
        (Motion::Left, (0, 0), "before"),
        (Motion::Right, (2, 1), "after"),
    ] {
        let doc = format!("before\n{TABLE}\nafter");
        let mut f = open(&doc);
        f.click_cell(at.0, at.1);
        f.key(if motion == Motion::Left { Motion::LineStart } else { Motion::LineEnd });
        f.key(motion);
        assert_eq!(f.focused(), None, "{motion:?}");
        f.key(Motion::LineEnd);
        f.type_text(" edited");
        assert_eq!(f.content(), doc.replace(text, &format!("{text} edited")), "{motion:?}");
    }
}

#[test]
fn the_arrows_enter_the_table_from_the_text_around_it() {
    for (motion, text, target) in [(Motion::Down, "before", (0, 0)), (Motion::Up, "after", (2, 0))] {
        let mut f = open(&format!("before\n{TABLE}\nafter"));
        f.click_line(text);
        f.key(Motion::LineStart);
        f.key(motion);
        assert_eq!(f.focused(), Some(target));
    }
    // ← from the line after it enters the last cell at its end, → from the line before it the
    // first at its start.
    let doc = format!("before\n{TABLE}\nafter");
    let mut f = open(&doc);
    f.click_line("after");
    f.key(Motion::LineStart);
    f.key(Motion::Left);
    assert_eq!(f.focused(), Some((2, 1)));
    f.type_text("X");
    f.click_line("before");
    f.key(Motion::LineEnd);
    f.key(Motion::Right);
    assert_eq!(f.focused(), Some((0, 0)));
    f.type_text("Y");
    assert_eq!(f.content(), doc.replace("delta", "deltaX").replace("Header", "YHeader"));
}

#[test]
fn right_enters_the_next_cell_at_its_start_and_left_the_previous_at_its_end() {
    let mut f = open(&format!("before\n\n{TABLE}\n\nafter"));
    f.click_cell(1, 0);
    f.key(Motion::LineEnd);
    f.key(Motion::Right);
    assert_eq!(f.focused(), Some((1, 1)));
    f.type_text("X");
    f.key(Motion::LineStart);
    f.key(Motion::Left);
    assert_eq!(f.focused(), Some((1, 0)));
    f.type_text("Y");
    f.click_line("after");
    assert_eq!(
        f.content(),
        format!("before\n\n{}\n\nafter", TABLE.replace("alpha", "alphaY").replace("bravo", "Xbravo"))
    );
}

#[test]
fn leaving_a_note_that_is_only_a_table_adds_a_line_and_keeps_the_table() {
    for (action, before) in [
        (Action::Move(Motion::Up, false), true),
        (Action::Move(Motion::Down, false), false),
        (Action::Outdent, true),
        (Action::ExitCodeBlock, false),
    ] {
        let mut f = open(TABLE);
        if before {
            f.click_cell(0, 0);
        } else {
            f.click_cell(2, 0);
        }
        f.act(action.clone());
        assert_eq!(f.focused(), None, "{action:?}");
        f.type_text("paragraph");
        let expected = if before { format!("paragraph\n{TABLE}") } else { format!("{TABLE}\nparagraph") };
        assert_eq!(f.content(), expected, "{action:?}");
        assert_eq!(f.rows().iter().filter(|row| row.starts_with('│')).count(), 3);
    }
}

#[test]
fn a_click_in_formatted_text_puts_the_caret_at_the_clicked_character() {
    let doc = format!("before\n\n{}\n\nafter", TABLE.replace("alpha", "**alphabet** and a \\| b"));
    let mut f = open(&doc);
    let (x, y) = f.cell_at(0, 1, 0);
    assert_eq!(f.rows()[usize::from(y)], "│ alphabet and a | b │ bravo  │");
    // The fourth letter of the bold word.
    f.act(Action::Click { x: x + 3, y, count: 1, extend: false });
    f.type_text("X");
    f.click_line("after");
    assert_eq!(f.content(), doc.replace("alphabet", "alpXhabet"));
}

#[test]
fn up_and_down_cross_the_wrapped_text_of_a_cell_before_changing_rows() {
    let long = "one two three four five six seven eight nine ten ".repeat(6);
    let mut f = open(&format!("before\n\n{}\n\nafter", TABLE.replace("alpha", long.trim())));
    f.click_cell(1, 0);
    f.key(Motion::LineStart);
    f.key(Motion::Down);
    assert_eq!(f.focused(), Some((1, 0)));
    f.key(Motion::LineEnd);
    f.key(Motion::Up);
    assert_eq!(f.focused(), Some((1, 0)));
    f.key(Motion::LineEnd);
    f.key(Motion::Down);
    assert_eq!(f.focused(), Some((2, 0)));
    f.key(Motion::Up);
    assert_eq!(f.focused(), Some((1, 0)));
    // Coming from below lands on the last wrapped row, so one ↓ leaves again.
    f.key(Motion::Down);
    assert_eq!(f.focused(), Some((2, 0)));
}

#[test]
fn selections_and_modified_arrows_stay_in_their_cell() {
    let mut f = open(&format!("before\n\n{TABLE}\n\nafter"));
    f.click_cell(1, 0);
    f.key(Motion::LineStart);
    f.act(Action::Move(Motion::LineEnd, true));
    assert_eq!(f.e.selected_text().as_deref(), Some("alpha"));
    f.key(Motion::Right);
    assert_eq!(f.focused(), Some((1, 0)));
    f.key(Motion::DocStart);
    assert_eq!(f.focused(), Some((1, 0)));
    f.key(Motion::DocEnd);
    assert_eq!(f.focused(), Some((1, 0)));
    // Shift-arrows past the cell's edge, select all, a double and a triple click: the cell.
    f.act(Action::Move(Motion::Up, true));
    f.act(Action::Move(Motion::Left, true));
    assert_eq!(f.e.selected_text().as_deref(), Some("alpha"));
    f.act(Action::SelectAll);
    assert_eq!(f.e.selected_text().as_deref(), Some("alpha"));
    let (x, y) = f.cell_at(0, 2, 1);
    f.act(Action::Click { x: x + 1, y, count: 2, extend: false });
    assert_eq!(f.e.selected_text().as_deref(), Some("delta"));
    f.act(Action::Click { x: x + 1, y, count: 3, extend: false });
    assert_eq!(f.e.selected_text().as_deref(), Some("delta"));
    assert_eq!(f.focused(), Some((2, 1)));
    // A drag out of the cell keeps the selection in it.
    f.click_cell(2, 1);
    f.act(Action::Drag { x: 0, y: 0 });
    assert_eq!(f.focused(), Some((2, 1)));
    assert_eq!(f.e.selected_text(), None);
}

#[test]
fn clicks_and_arrows_through_text_tables_and_text() {
    for layout in ["text-table-text", "table-text-table"] {
        let doc = if layout == "text-table-text" {
            format!("before\n\n{TABLE}\n\nafter\nlast")
        } else {
            format!("{TABLE}\n\nbefore\n\n{TABLE}\n\nafter\nlast")
        };
        let mut f = open(&doc);
        f.e.set_selection(Selection::caret(doc.find("before").unwrap()));
        for text in ["after", "before", "last"] {
            f.click_line(text);
            f.key(Motion::LineStart);
            f.type_text("X");
            assert!(f.rows().contains(&format!("X{text}")));
        }
        f.click_line("Xafter");
        f.key(Motion::LineStart);
        f.key(Motion::Down);
        f.type_text("Y");
        assert_eq!(
            f.content(),
            doc.replace("after", "Xafter").replace("before", "Xbefore").replace("last", "YXlast"),
            "{layout}"
        );
    }
}

#[test]
fn clicking_text_after_a_tall_edited_cell_uses_the_clicked_line_and_character() {
    let doc = format!("before words\n\n{TABLE}\n\nafter words\nlast words");
    let mut f = open(&doc);
    f.click_cell(1, 0);
    f.key(Motion::LineEnd);
    let extra = " long text".repeat(45);
    f.type_text(&extra);
    assert_eq!(f.focused(), Some((1, 0)));
    let y = f.rows().iter().position(|row| row == "after words").expect("the line is on screen") as u16;
    f.act(Action::Click { x: 3, y, count: 1, extend: false });
    f.type_text("X");
    assert_eq!(
        f.content(),
        doc.replace("alpha", &format!("alpha{extra}")).replace("after words", "aftXer words")
    );
    f.click_line("before words");
    f.key(Motion::LineStart);
    f.type_text("Y");
    assert!(f.rows().contains(&"Ybefore words".to_owned()));
}

#[test]
fn empty_cells_and_row_boundaries_are_editable_both_ways() {
    let table = "| A | B |\n| --- | --- |\n|  |  |\n| C | D |";
    let mut f = open(&format!("before\n\n{table}\n\nafter"));
    f.click_cell(1, 0);
    assert_eq!(f.focused(), Some((1, 0)));
    f.key(Motion::Right);
    assert_eq!(f.focused(), Some((1, 1)));
    f.type_text("empty");
    f.key(Motion::LineEnd);
    f.key(Motion::Right);
    assert_eq!(f.focused(), Some((2, 0)));
    f.type_text("X");
    f.key(Motion::LineStart);
    f.key(Motion::Left);
    assert_eq!(f.focused(), Some((1, 1)));
    f.type_text("Y");
    f.act(Action::SoftBreak);
    f.type_text("line");
    f.click_line("after");
    assert_eq!(
        f.content(),
        format!(
            "before\n\n{}\n\nafter",
            table.replace("|  |  |", "|  | emptyY<br>line |").replace("| C |", "| XC |")
        )
    );
}

// --- beyond the desktop's specs -----------------------------------------------------------------

#[test]
fn typing_in_a_cell_keeps_the_row_a_row() {
    let doc = format!("{TABLE}\n\nend");
    let mut f = open(&doc);
    f.click_cell(1, 0);
    f.key(Motion::LineEnd);
    // A `|` is written escaped, a pasted line break as `<br>`, and the keys that would join
    // or split lines stop at the cell's edges.
    f.type_text("|x");
    f.act(Action::Paste("two\nlines | here".into()));
    assert!(f.content().contains("| alpha\\|xtwo<br>lines \\| here | bravo |"), "{}", f.content());
    f.key(Motion::LineStart);
    f.act(Action::Backspace);
    f.act(Action::BackspaceWord);
    f.key(Motion::LineEnd);
    f.act(Action::Delete);
    f.act(Action::DeleteWord);
    assert!(f.content().contains("| alpha\\|xtwo<br>lines \\| here | bravo |"), "{}", f.content());
    f.act(Action::Cut);
    assert_eq!(f.content().lines().count(), doc.lines().count());
    // Blanks typed at the end of a cell are kept while it is edited, and gone when it is left.
    f.click_cell(2, 1);
    f.key(Motion::LineEnd);
    f.type_text("  z");
    assert!(f.content().contains("| charlie | delta  z |"), "{}", f.content());
    f.type_text(" ");
    assert_eq!(f.focused(), Some((2, 1)));
    f.type_text("y");
    assert!(f.content().contains("| charlie | delta  z y |"), "{}", f.content());
    // Undo goes back through the cell's edits.
    f.act(Action::Undo);
    f.act(Action::Undo);
    assert!(f.content().contains("delta  z |") || f.content().contains("delta |"), "{}", f.content());
}

#[test]
fn a_ragged_table_is_squared_when_a_cell_is_left_by_key() {
    let doc = "| a | b | c |\n|---|---|---|\n| 1 |\n| 2 | 3 |\n\nend";
    let mut f = open(doc);
    f.click_cell(1, 0);
    f.act(Action::Indent);
    assert_eq!(f.focused(), Some((1, 1)));
    assert_eq!(f.content(), "| a | b | c |\n| --- | --- | --- |\n| 1 |  |  |\n| 2 | 3 |  |\n\nend");
    f.act(Action::Undo);
    assert_eq!(f.content(), doc);
}

#[test]
fn every_layout_is_fresh_after_random_table_edits() {
    // A cheap generator: the same walk every run.
    let mut seed = 0x2545_f491_4f6c_dd1du64;
    let mut next = move |bound: usize| {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        (seed % bound as u64) as usize
    };
    let doc = format!("intro\n\n{TABLE}\n\nmiddle | not a table\n\n{TABLE}\nafter");
    let mut f = open(&doc);
    f.e.set_viewport(40, 12);
    for step in 0..600 {
        let action = match next(16) {
            0 => Action::Insert('|'),
            1 => Action::Insert('-'),
            2 => Action::Insert(' '),
            3 => Action::Insert('x'),
            4 => Action::Newline,
            5 => Action::Backspace,
            6 => Action::Delete,
            7 => Action::Indent,
            8 => Action::Outdent,
            9 => Action::Undo,
            10 => Action::Move(Motion::Up, next(4) == 0),
            11 => Action::Move(Motion::Down, next(4) == 0),
            12 => Action::Move(Motion::Left, next(4) == 0),
            13 => Action::Move(Motion::Right, next(4) == 0),
            14 => Action::Click {
                x: next(40) as u16,
                y: next(12) as u16,
                count: 1 + next(2) as u8,
                extend: false,
            },
            _ => Action::ExitCodeBlock,
        };
        f.act(action.clone());
        // What is cached equals what a fresh editor on the same text and selection shows.
        let mut fresh = Editor::new(&f.content());
        fresh.set_viewport(40, 12);
        fresh.sel = f.e.sel;
        fresh.stick_end = f.e.stick_end;
        fresh.top = f.e.top;
        let (shown, expected) = (f.rows(), fresh.view().rows.iter().map(ViewRow::text).collect::<Vec<_>>());
        assert_eq!(shown, expected, "step {step}: {action:?}\n{}", f.content());
        let view = f.e.view();
        assert!(view.cursor.is_some(), "step {step}: {action:?} lost the caret\n{}", f.content());
    }
}
