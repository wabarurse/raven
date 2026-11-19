//! Live preview, reading mode and find: what is shown, and that the caret, the selection and the
//! pointer agree with it across hidden markers, glyphs, wide characters and wrapped rows.

use super::scan::{Carry, scan_line};
use super::*;

fn editor(text: &str, width: u16, height: u16) -> Editor {
    let mut editor = Editor::new(text);
    editor.set_viewport(width, height);
    editor
}

fn rows(editor: &mut Editor) -> Vec<String> {
    editor.view().rows.iter().map(ViewRow::text).collect()
}

fn mv(editor: &mut Editor, motion: Motion) {
    editor.apply(Action::Move(motion, false), 0);
}

fn click(editor: &mut Editor, x: u16, y: u16) {
    editor.apply(Action::Click { x, y, count: 1, extend: false }, 0);
}

fn caret(editor: &Editor) -> usize {
    assert!(editor.selection().is_empty(), "expected a caret, got {:?}", editor.selection());
    editor.selection().head
}

/// The offset of `needle` in the document, in chars.
fn at(editor: &Editor, needle: &str) -> usize {
    let text = editor.text();
    text[..text.find(needle).unwrap_or_else(|| panic!("{needle:?} is in the note"))].chars().count()
}

/// Every cached layout and highlighted line must equal what building it afresh gives.
fn assert_fresh(editor: &mut Editor) {
    let content = editor.text();
    let mut carry = Carry::default();
    for (index, line) in content.split('\n').enumerate() {
        let record = scan_line(line, carry);
        assert_eq!(editor.lines[index], record, "line {index}: {line:?}");
        carry = record.carry;
    }
    let cached: Vec<Option<Rc<Layout>>> = editor.layouts.clone();
    let tokens: Vec<Option<highlight::Tokens>> =
        editor.code.iter().map(|code| code.as_ref().map(|code| code.tokens.clone())).collect();
    editor.layouts.iter_mut().for_each(|layout| *layout = None);
    editor.code.iter_mut().for_each(|code| *code = None);
    for (line, old) in cached.iter().enumerate() {
        let Some(old) = old else { continue };
        if old.form != editor.form_of(line) {
            continue;
        }
        let fresh = editor.layout(line);
        assert_eq!(**old, *fresh, "line {line} ({:?}) kept a stale layout", editor.line_text(line));
    }
    for (line, old) in tokens.iter().enumerate() {
        let Some(old) = old else { continue };
        if editor.lines[line].kind == LineKind::FenceBody {
            assert_eq!(*old, editor.code_tokens(line).tokens, "line {line} kept stale highlighting");
        }
    }
}

const NOTE: &str = "# Title\n\nSome **bold** and *soft* text with `code`.\n\n- first item\n    - nested item\n- [ ] open task\n- [x] done task\n\n> quoted words\n\n---\n\nlast [link](https://x.y) line";

#[test]
fn every_line_but_the_carets_is_rendered() {
    let mut e = editor(NOTE, 60, 20);
    // The caret starts on the heading: that line is source, with the rule under it.
    assert_eq!(
        rows(&mut e),
        [
            "# Title",
            "─",
            "",
            "Some bold and soft text with code.",
            "",
            "• first item",
            "    ◦ nested item",
            "☐ open task",
            "☑ done task",
            "",
            "▎ quoted words",
            "",
            "─",
            "",
            "last link line",
        ]
    );
    assert!(e.view().rows[1].is_virtual());
    // On the paragraph: the heading renders, the paragraph shows its markers.
    e.set_selection(Selection::caret(at(&e, "Some")));
    let shown = rows(&mut e);
    assert_eq!(shown[0], "Title");
    assert_eq!(shown[3], "Some **bold** and *soft* text with `code`.");
    // The document itself never changes.
    assert_eq!(e.text(), NOTE);
    assert_eq!(e.revision(), 0);
}

#[test]
fn a_selection_reveals_every_line_it_touches() {
    let mut e = editor(NOTE, 60, 20);
    e.set_selection(Selection { anchor: at(&e, "first"), head: at(&e, "open") });
    let shown = rows(&mut e);
    assert_eq!(&shown[5..9], ["- first item", "    - nested item", "- ☐ open task", "☑ done task"]);
    // Select all: everything is source (the task boxes stay boxes, as on the desktop).
    e.apply(Action::SelectAll, 0);
    let shown = rows(&mut e);
    assert_eq!(shown[0], "# Title");
    assert_eq!(shown[10], "> quoted words");
    assert_eq!(shown[12], "---");
    assert_eq!(shown[14], "last [link](https://x.y) line");
}

#[test]
fn source_mode_shows_everything_and_reading_mode_nothing_raw() {
    let mut e = editor(NOTE, 60, 20);
    e.set_mode(Mode::Source);
    let source = rows(&mut e);
    assert_eq!(source.join("\n"), NOTE, "source mode is the note, character for character");
    e.set_mode(Mode::Reading);
    let reading = rows(&mut e);
    assert_eq!(reading[0], "Title");
    assert_eq!(reading[14], "last link line");
    assert!(reading.iter().all(|row| !row.contains("**") && !row.contains('`') && !row.contains("- [")));
    assert_eq!(e.view().cursor, None, "a note being read has no caret");
    e.set_mode(Mode::Live);
    assert!(e.view().cursor.is_some());
}

#[test]
fn moving_down_keeps_the_screen_column_across_hidden_markers() {
    //            0123456789
    let text = "plain line\n**bold** text here\n- [ ] a task\nlast line";
    let mut e = editor(text, 40, 10);
    e.set_selection(Selection::caret(6)); // plain |line
    // Line 1 is drawn "bold text here": cell 6 is the `e` of "text", source col 10.
    mv(&mut e, Motion::Down);
    assert_eq!(caret(&e), 11 + 10);
    // Now revealed, the caret's cell follows the source; the column aimed for is still 6.
    assert_eq!(e.view().cursor, Some((10, 1)));
    // Line 2 is drawn "☐ a task": cell 6 is the `s`.
    mv(&mut e, Motion::Down);
    assert_eq!(caret(&e), at(&e, "sk"));
    mv(&mut e, Motion::Down);
    assert_eq!(caret(&e), at(&e, "last") + 6);
    // And back up the same way.
    mv(&mut e, Motion::Up);
    assert_eq!(caret(&e), at(&e, "sk"));
    mv(&mut e, Motion::Up);
    assert_eq!(caret(&e), 11 + 10);
    mv(&mut e, Motion::Up);
    assert_eq!(caret(&e), 6);
}

#[test]
fn a_click_on_rendered_text_lands_on_the_character_under_the_pointer() {
    let mut e = editor(NOTE, 60, 20);
    e.set_selection(Selection::caret(e.len_chars())); // park the caret on the last line
    let shown = rows(&mut e);
    assert_eq!(shown[0], "Title");
    assert_eq!(shown[3], "Some bold and soft text with code.");
    // "Title": the T is the first cell; in the source it comes after "# ".
    click(&mut e, 0, 0);
    assert_eq!(caret(&e), 2);
    // The line is now source and the caret sits on the same character.
    assert_eq!(e.view().cursor, Some((2, 0)));
    e.set_selection(Selection::caret(e.len_chars()));
    // "Some bold and soft": cell 7 is the `l` of bold, cell 14 the `s` of soft.
    click(&mut e, 7, 3);
    assert_eq!(caret(&e), at(&e, "ld**"));
    e.set_selection(Selection::caret(e.len_chars()));
    click(&mut e, 14, 3);
    assert_eq!(caret(&e), at(&e, "soft"));
    e.set_selection(Selection::caret(e.len_chars()));
    // The bullet is the `-`; the nested one sits behind its indent.
    click(&mut e, 0, 5);
    assert_eq!(caret(&e), at(&e, "- first"));
    e.set_selection(Selection::caret(e.len_chars()));
    click(&mut e, 6, 6);
    assert_eq!(caret(&e), at(&e, "nested"));
    e.set_selection(Selection::caret(e.len_chars()));
    // Past the end of a rendered line is the end of the line, behind the hidden backtick.
    click(&mut e, 50, 3);
    assert_eq!(caret(&e), at(&e, "\n\n- first"));
    e.set_selection(Selection::caret(0));
    // A click on the link's text follows it and leaves the caret (K5, phase 6); beside it the
    // click places the caret, and from then on the line is source.
    let outcome = e.apply(Action::Click { x: 6, y: 14, count: 1, extend: false }, 0);
    assert_eq!(outcome.follow, Some(Follow::External { url: "https://x.y".into() }));
    assert_eq!(caret(&e), 0);
    click(&mut e, 2, 14);
    assert_eq!(caret(&e), at(&e, "st [link]"));
    // The link's text maps into the brackets.
    click(&mut e, 7, 14);
    assert_eq!(caret(&e), at(&e, "ink]"));
}

#[test]
fn wide_characters_and_hidden_markers_together() {
    let text = "top\n**日本語** と `コード` です";
    let mut e = editor(text, 40, 6);
    // Drawn "日本語 と コード です": 日 covers cells 0–1, 本 2–3, 語 4–5.
    assert_eq!(rows(&mut e)[1], "日本語 と コード です");
    let line = 4; // offset of the line's first char
    // Cell 6 is the blank after the bold word: its position is behind the closing `**`.
    for (x, expected) in [(0, 2), (1, 3), (2, 3), (3, 4), (4, 4), (5, 5), (6, 7)] {
        e.set_selection(Selection::caret(0));
        click(&mut e, x, 1);
        assert_eq!(caret(&e), line + expected, "cell {x}");
    }
    // コ starts at cell 10 (after "日本語 と "); in the source it follows the opening backtick.
    e.set_selection(Selection::caret(0));
    click(&mut e, 10, 1);
    assert_eq!(caret(&e), at(&e, "コ"));
    // Selecting 本 from the keyboard paints its two cells, on the revealed line.
    e.set_selection(Selection { anchor: line + 3, head: line + 4 });
    let view = e.view();
    assert_eq!(view.rows[1].text(), "**日本語** と `コード` です");
    assert_eq!(view.rows[1].selected, Some((4, 6)));
    // The same selection while reading: the markers are hidden, 本 is at cells 2–3.
    e.set_mode(Mode::Reading);
    assert_eq!(e.view().rows[1].selected, Some((2, 4)));
}

#[test]
fn a_wrapped_rendered_line_maps_rows_and_columns() {
    let text = "x\n**one** two *three* four five six seven eight nine ten\nend";
    let mut e = editor(text, 21, 8); // wraps at 20 cells
    assert_eq!(rows(&mut e), ["x", "one two three four ", "five six seven eight ", "nine ten", "end"]);
    // A click on the second row of the rendered line.
    click(&mut e, 5, 2);
    assert_eq!(caret(&e), at(&e, "six"));
    // Revealed, the line is longer and wraps differently; the caret is still on "six".
    assert_eq!(rows(&mut e), ["x", "**one** two *three* ", "four five six seven ", "eight nine ten", "end"]);
    assert_eq!(e.view().cursor, Some((10, 2)));
    // Up and down move by visual row inside the revealed line and out of it.
    mv(&mut e, Motion::Up);
    assert_eq!(caret(&e), 2 + 10);
    mv(&mut e, Motion::Up);
    assert_eq!(caret(&e), 1);
    // Leaving the line renders it again.
    assert_eq!(rows(&mut e)[1], "one two three four ");
    // A click right of a wrapped row lands at the end of that row and the caret stays on it,
    // though the same position is also the start of the row below.
    click(&mut e, 5, 2);
    click(&mut e, 20, 2);
    assert_eq!(caret(&e), at(&e, "eight"));
    assert_eq!(e.view().cursor, Some((20, 2)));
    // Typing there continues the upper row's text.
    mv(&mut e, Motion::Down);
    assert_eq!(e.view().cursor.map(|(_, y)| y), Some(3));
}

#[test]
fn home_and_end_stop_at_the_visual_row_first_then_at_the_line() {
    let mut e = editor("    indented words that wrap onto a second row of the pane", 31, 6);
    e.set_mode(Mode::Source);
    assert_eq!(rows(&mut e), ["    indented words that wrap ", "onto a second row of the pane"]);
    e.set_selection(Selection::caret(40));
    mv(&mut e, Motion::LineEnd);
    assert_eq!(caret(&e), 58);
    mv(&mut e, Motion::LineStart);
    assert_eq!(caret(&e), 29, "Home: the start of the visual row");
    mv(&mut e, Motion::LineStart);
    assert_eq!(caret(&e), 4, "again: the line, behind its indentation");
    mv(&mut e, Motion::LineStart);
    assert_eq!(caret(&e), 0, "and again: the very start");
    mv(&mut e, Motion::LineStart);
    assert_eq!(caret(&e), 4, "which toggles");
    mv(&mut e, Motion::LineEnd);
    assert_eq!(caret(&e), 29, "End: the end of the visual row");
    assert_eq!(e.view().cursor, Some((29, 0)), "drawn at the end of the upper row");
    mv(&mut e, Motion::LineEnd);
    assert_eq!(caret(&e), 58, "again: the end of the line");
}

#[test]
fn the_caret_cell_is_the_cell_a_click_there_would_pick() {
    // Whatever the caret reached by keyboard, a click on its cell must give the same position.
    let text = "# 見出し *with* style\n\n- [ ] task **one** `x`\n    - nested ==mark== [[link|shown]]\n> quote ~~gone~~ text\n\nplain 日本語 tail\n1. numbered %%hidden%% item\n```rust\nlet s = \"日本\";\n```\nend";
    for width in [14u16, 23, 40] {
        let mut e = editor(text, width, 30);
        let mut steps = 0;
        loop {
            let head = e.selection().head;
            let Some((x, y)) = e.view().cursor else { panic!("the caret is in view at {head}") };
            let hit = e.hit_at_cell(x, i32::from(y));
            assert_eq!(hit.offset, head, "width {width}: the caret at {head} is drawn at ({x}, {y})");
            if head == e.len_chars() {
                break;
            }
            mv(&mut e, Motion::Right);
            assert!(e.selection().head > head, "→ moves forward from {head}");
            steps += 1;
        }
        assert!(steps > 100);
        // And the same walking up by visual rows from the end.
        loop {
            let head = e.selection().head;
            let (x, y) = e.view().cursor.expect("the caret is in view");
            assert_eq!(e.hit_at_cell(x, i32::from(y)).offset, head, "width {width}");
            if head == 0 {
                break;
            }
            mv(&mut e, Motion::Up);
            assert!(e.selection().head < head);
        }
    }
}

#[test]
fn every_cell_of_a_rendered_row_maps_to_a_position_drawn_at_or_before_it() {
    let text = "# 見出し *with* style\n- [ ] task **one** `x` and more words to wrap around the edge\n    - nested ==mark== [[link|shown]]\n> quote ~~gone~~ text that also has to wrap somewhere\n1. numbered %%hidden%% item\n\tindented\tby tabs";
    for width in [12u16, 19, 33, 80] {
        let mut e = editor(text, width, 40);
        e.set_mode(Mode::Reading);
        let view = e.view();
        for (y, row) in view.rows.iter().enumerate() {
            if row.is_virtual() {
                continue;
            }
            let layout = &row.layout;
            let mut previous = None;
            for x in 0..width {
                let (offset, _) = layout.offset_at(row.row, usize::from(x));
                let col = layout.col_of(row.row, offset);
                // The position is drawn at the cell or left of it (inside a wide character or a
                // unit), or just right of it (the right half of one) — never further away.
                let reach = usize::from(x).max(usize::from(row.lead())) + 2;
                assert!(col <= reach, "width {width}, row {y}, cell {x}: offset {offset} is at {col}");
                // Positions never go backwards along a row.
                assert!(previous.is_none_or(|before| offset >= before), "width {width}, row {y}, cell {x}");
                previous = Some(offset);
                assert!(layout.rows[row.row].start <= offset && offset <= layout.rows[row.row].end);
            }
        }
    }
}

#[test]
fn a_task_box_is_one_step_for_the_caret_and_flips_on_a_click() {
    let mut e = editor("- [ ] buy milk\nnext", 40, 5);
    assert_eq!(rows(&mut e)[0], "- ☐ buy milk");
    e.set_selection(Selection::caret(2));
    mv(&mut e, Motion::Right);
    assert_eq!(caret(&e), 5, "→ steps over the box");
    mv(&mut e, Motion::Left);
    assert_eq!(caret(&e), 2, "← steps back over it");
    mv(&mut e, Motion::WordRight);
    assert!(caret(&e) >= 5);
    // A click on the box flips it and leaves the caret where it was.
    e.set_selection(Selection::caret(e.len_chars()));
    assert_eq!(rows(&mut e)[0], "☐ buy milk");
    let outcome = e.apply(Action::Click { x: 0, y: 0, count: 1, extend: false }, 0);
    assert!(outcome.changed);
    assert_eq!(e.text(), "- [x] buy milk\nnext");
    assert_eq!(caret(&e), e.len_chars());
    assert_eq!(rows(&mut e)[0], "☑ buy milk");
    click(&mut e, 0, 0);
    assert_eq!(e.text(), "- [ ] buy milk\nnext");
    // One undo per flip.
    e.apply(Action::Undo, 0);
    assert_eq!(e.text(), "- [x] buy milk\nnext");
    // Backspace behind the box takes the whole box; in source mode it is three characters.
    e.set_selection(Selection::caret(5));
    e.apply(Action::Backspace, 0);
    assert_eq!(e.text(), "-  buy milk\nnext");
    let mut e = editor("- [ ] buy milk", 40, 5);
    e.set_mode(Mode::Source);
    e.set_selection(Selection::caret(2));
    mv(&mut e, Motion::Right);
    assert_eq!(caret(&e), 3);
    // Source mode has no box to click.
    click(&mut e, 3, 0);
    assert_eq!(e.text(), "- [ ] buy milk");
}

#[test]
fn reading_is_read_only_but_selects_scrolls_and_copies() {
    let text: String = (0..40).map(|n| format!("line **{n}** here\n")).collect();
    let mut e = editor(&text, 30, 10);
    e.set_mode(Mode::Reading);
    for action in [
        Action::Insert('x'),
        Action::Paste("pasted".into()),
        Action::Newline,
        Action::Backspace,
        Action::Delete,
        Action::Cut,
        Action::Indent,
        Action::Format(Format::Bold),
        Action::ToggleTask,
        Action::Undo,
    ] {
        assert!(!e.apply(action.clone(), 0).changed, "{action:?} edits while reading");
    }
    assert_eq!(e.text(), text);
    // The arrows scroll.
    assert_eq!(rows(&mut e)[0], "line 0 here");
    mv(&mut e, Motion::Down);
    assert_eq!(rows(&mut e)[0], "line 1 here");
    mv(&mut e, Motion::PageDown);
    assert_eq!(rows(&mut e)[0], "line 10 here");
    mv(&mut e, Motion::DocEnd);
    assert_eq!(rows(&mut e)[8], "line 39 here");
    mv(&mut e, Motion::DocStart);
    assert_eq!(rows(&mut e)[0], "line 0 here");
    // A drag selects what it covers and nothing reveals its source.
    click(&mut e, 5, 1);
    e.apply(Action::Drag { x: 9, y: 2 }, 0);
    let view = e.view();
    assert_eq!(view.rows[1].text(), "line 1 here");
    assert_eq!(view.rows[1].selected, Some((5, 12)));
    assert_eq!(view.rows[2].selected, Some((0, 9)));
    assert_eq!(view.cursor, None);
    // What is copied is the note's text between the two points.
    let copied = e.apply(Action::Copy, 0).clipboard.expect("copy gives text");
    assert_eq!(copied, "1** here\nline **2** he");
    e.apply(Action::SelectAll, 0);
    assert_eq!(e.apply(Action::Copy, 0).clipboard.as_deref(), Some(text.as_str()));
}

#[test]
fn a_code_block_shows_its_fences_only_with_the_caret_inside() {
    let text = "before\n```rust\nlet x = 1;\n```\nafter";
    let mut e = editor(text, 40, 8);
    assert_eq!(rows(&mut e), ["before", "", "let x = 1;", "", "after"]);
    let view = e.view();
    assert_eq!(view.rows[1].layout.badge.as_deref(), Some("rust"));
    assert!(view.rows[1..4].iter().all(|row| row.layout.fill == Fill::Code));
    // The code is coloured by the highlighter.
    let colours: std::collections::HashSet<_> =
        view.rows[2].segs().iter().filter_map(|seg| seg.face.color).collect();
    assert!(colours.len() >= 2, "{colours:?}");
    // With the caret anywhere in the block, both fences show.
    mv(&mut e, Motion::Down);
    mv(&mut e, Motion::Down);
    assert_eq!(rows(&mut e), ["before", "```rust", "let x = 1;", "```", "after"]);
    mv(&mut e, Motion::Down);
    mv(&mut e, Motion::Down);
    assert_eq!(rows(&mut e), ["before", "", "let x = 1;", "", "after"]);
    // A block in a language no grammar knows is still a block.
    let mut e = editor("```nonsense\nplain\n```\n", 40, 8);
    e.set_mode(Mode::Reading);
    let view = e.view();
    assert_eq!(view.rows[1].text(), "plain");
    assert!(view.rows[1].segs().iter().all(|seg| seg.face.color.is_none() && seg.face.has(Face::CODE)));
}

#[test]
fn an_edit_in_a_code_block_rehighlights_what_it_changes_and_no_more() {
    let text = "```rust\nlet a = 1;\nlet b = 2;\nlet c = 3;\n```\n";
    let mut e = editor(text, 40, 8);
    e.set_mode(Mode::Reading);
    e.view();
    e.set_mode(Mode::Source);
    let colours = |e: &mut Editor, line: usize| -> Vec<Option<(u8, u8, u8)>> {
        e.layout(line).segs.iter().map(|seg| seg.face.color).collect()
    };
    let plain = colours(&mut e, 3);
    // Typing in line 1 leaves the highlighter where it was: line 3 keeps its cached result.
    e.set_selection(Selection::caret(at(&e, " = 1")));
    e.apply(Action::Insert('a'), 0);
    assert!(e.code[3].is_some(), "an edit that changes no state keeps the lines below");
    assert_fresh(&mut e);
    // Opening a comment above turns the lines below into comment.
    e.set_selection(Selection::caret(at(&e, "let a")));
    e.apply(Action::Paste("/* ".into()), 0);
    assert!(e.code[3].is_none(), "the lines below are highlighted again");
    let commented = colours(&mut e, 3);
    assert_ne!(commented, plain);
    assert_eq!(commented.len(), 1, "one comment colour");
    // Changing the language re-highlights the block too.
    e.apply(Action::Undo, 0);
    assert_eq!(colours(&mut e, 3), plain);
    e.set_selection(Selection::caret(7));
    e.apply(Action::Backspace, 0);
    e.apply(Action::Backspace, 0);
    e.apply(Action::Backspace, 0);
    assert_eq!(e.line_text(0), "```r");
    assert_ne!(colours(&mut e, 3), plain);
    assert_fresh(&mut e);
}

#[test]
fn the_rule_under_a_first_level_heading_is_not_a_place_for_the_caret() {
    let mut e = editor("# One\nbelow\n# Two", 20, 8);
    e.set_selection(Selection::caret(3));
    assert_eq!(rows(&mut e), ["# One", "─", "below", "Two", "─"]);
    mv(&mut e, Motion::Down);
    assert_eq!(caret(&e), 6 + 3, "↓ goes past the rule to the next line");
    // Going back up aims for the same cell of the heading as it is drawn now — "One", whose
    // third cell is its end.
    mv(&mut e, Motion::Up);
    assert_eq!(caret(&e), 5);
    // A click on the rule is the end of the heading.
    e.set_selection(Selection::caret(8));
    click(&mut e, 4, 1);
    assert_eq!(caret(&e), 5);
    // Source mode has no rule.
    e.set_mode(Mode::Source);
    assert_eq!(rows(&mut e), ["# One", "below", "# Two"]);
}

#[test]
fn wrapped_rows_of_list_items_and_quotes_hang_under_their_text() {
    let long = "the quick brown fox jumps over the lazy dog";
    let text = format!(
        "- first {long}\n  - nested {long}\n  - [ ] task {long}\n1. ordered {long}\n> quote {long}\nplain {long}\nend"
    );
    let mut e = editor(&text, 31, 30);
    e.set_selection(Selection::caret(e.len_chars()));
    let shown = rows(&mut e);
    assert_eq!(
        shown,
        [
            "• first the quick brown fox ",
            "  jumps over the lazy dog",
            "  ◦ nested the quick brown fox ",
            "    jumps over the lazy dog",
            "  ☐ task the quick brown fox ",
            "    jumps over the lazy dog",
            "1. ordered the quick brown fox ",
            "   jumps over the lazy dog",
            "▎ quote the quick brown fox ",
            "▎ jumps over the lazy dog",
            "plain the quick brown fox ",
            "jumps over the lazy dog",
            "end",
        ]
    );
    // On the caret's line the raw prefix is wider, and the rows follow it.
    e.set_selection(Selection::caret(at(&e, "task")));
    let shown = rows(&mut e);
    assert_eq!(&shown[4..6], ["  - ☐ task the quick brown fox ", "      jumps over the lazy dog"]);
    // The selection on a hanging row starts at the text, not at the edge.
    e.set_selection(Selection { anchor: at(&e, "first"), head: at(&e, "\n  - nested") });
    let view = e.view();
    assert_eq!(view.rows[1].text(), "  jumps over the lazy dog");
    assert_eq!(view.rows[1].selected, Some((2, 25)));
    // A click left of a hanging row is the row's first character.
    e.set_selection(Selection::caret(e.len_chars()));
    click(&mut e, 0, 1);
    assert_eq!(caret(&e), at(&e, "jumps"));
}

#[test]
fn a_comment_hides_until_the_caret_is_on_its_line_and_may_span_lines() {
    let mut e = editor("top\nkeep %%secret%% this\n%% open\nstill hidden\nclosed %% shown\nend", 40, 8);
    assert_eq!(rows(&mut e), ["top", "keep  this", "", "", " shown", "end"]);
    mv(&mut e, Motion::Down);
    assert_eq!(rows(&mut e)[1], "keep %%secret%% this");
    // Closing the comment earlier shows the lines after it again.
    e.set_selection(Selection::caret(at(&e, " open")));
    e.apply(Action::Paste("%%".into()), 0);
    e.set_selection(Selection::caret(0));
    let shown = rows(&mut e);
    assert_eq!(&shown[2..5], [" open", "still hidden", "closed "]);
    assert_fresh(&mut e);
}

#[test]
fn find_counts_matches_and_walks_them_in_both_directions() {
    let mut e = editor("Alpha beta\n**alpha** gamma\nALPHA\nnone", 40, 8);
    e.find_set("alpha");
    assert_eq!(e.find_status(), Some((1, 3)), "the caret at the start is in the first match");
    // Next searches from the end of the selection, so the first Enter takes the match at the caret.
    assert!(e.find_next());
    assert_eq!((e.selected_text().as_deref(), e.find_status()), (Some("Alpha"), Some((1, 3))));
    assert!(e.find_next());
    assert_eq!(e.selected_text().as_deref(), Some("alpha"));
    assert_eq!(e.find_status(), Some((2, 3)));
    assert!(e.find_next());
    assert_eq!(e.selected_text().as_deref(), Some("ALPHA"));
    assert!(e.find_next());
    assert_eq!(
        (e.selected_text().as_deref(), e.find_status()),
        (Some("Alpha"), Some((1, 3))),
        "next wraps to the first"
    );
    assert!(e.find_prev());
    assert_eq!(e.selected_text().as_deref(), Some("ALPHA"), "previous wraps to the last");
    // Matches are painted where the text is drawn: behind the hidden `**` on the rendered line.
    let view = e.view();
    assert_eq!(view.rows[1].text(), "alpha gamma");
    assert_eq!(view.rows[1].matches, vec![(0, 5)]);
    assert_eq!(view.rows[0].matches, vec![(0, 5)]);
    // An edit keeps the matches current.
    e.set_selection(Selection::caret(e.len_chars()));
    e.apply(Action::Paste(" alpha".into()), 0);
    assert_eq!(e.find_status().map(|(_, total)| total), Some(4));
    e.find_set("zzz");
    assert_eq!(e.find_status(), Some((0, 0)));
    assert!(!e.find_next());
    e.find_set("");
    assert_eq!(e.find_status(), Some((0, 0)));
    e.find_close();
    assert_eq!(e.find_status(), None);
    assert!(e.view().rows.iter().all(|row| row.matches.is_empty()));
}

#[test]
fn switching_modes_keeps_the_text_the_selection_and_the_undo_history() {
    let mut e = editor("one **two** three", 40, 5);
    e.set_selection(Selection { anchor: 6, head: 9 });
    e.apply(Action::Format(Format::Bold), 0);
    assert_eq!(e.text(), "one two three");
    for mode in [Mode::Source, Mode::Reading, Mode::Live] {
        e.set_mode(mode);
        assert_eq!(e.text(), "one two three");
        assert_eq!(e.selected_text().as_deref(), Some("two"));
    }
    e.apply(Action::Undo, 0);
    assert_eq!(e.text(), "one **two** three");
}

#[test]
fn random_edits_in_live_preview_keep_layouts_and_highlighting_fresh() {
    let start = "# heading\n\n- [ ] task **one**\n    - nested `code`\n```rust\nlet a = 1; /* x */\nlet b = \"s\";\n```\n> quote %%c%% text\nsome ==plain== text here\n";
    let mut e = editor(start, 24, 8);
    let mut seed = 0x9e37_79b9_7f4a_7c15u64;
    let mut next = |bound: usize| {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        (seed % bound as u64) as usize
    };
    let motions = [
        Motion::Left,
        Motion::Right,
        Motion::Up,
        Motion::Down,
        Motion::WordLeft,
        Motion::WordRight,
        Motion::LineStart,
        Motion::LineEnd,
        Motion::PageUp,
        Motion::PageDown,
        Motion::DocStart,
        Motion::DocEnd,
    ];
    let pieces = [
        "a",
        " ",
        "\n",
        "```\n",
        "```rust\n",
        "- ",
        "- [ ] ",
        "#",
        "> ",
        "**",
        "*",
        "`",
        "==",
        "%%",
        "[[x]]",
        "/*",
        "*/",
        "\"",
        "日本",
        "\t",
        "x y z",
        "1. ",
        "    ",
    ];
    for step in 0..2500u64 {
        let action = match next(18) {
            0..=3 => Action::Paste(pieces[next(pieces.len())].to_string()),
            4 => Action::Insert(pieces[next(pieces.len())].chars().next().unwrap()),
            5 => Action::Backspace,
            6 => Action::Delete,
            7 => Action::Newline,
            8 => [Action::Indent, Action::Outdent, Action::BackspaceWord, Action::DeleteWord, Action::Cut]
                [next(5)]
            .clone(),
            9 => [Action::Undo, Action::Redo][next(2)].clone(),
            10 => Action::Click {
                x: next(24) as u16,
                y: next(8) as u16,
                count: 1 + next(3) as u8,
                extend: next(2) == 0,
            },
            11 => Action::Drag { x: next(24) as u16, y: next(11) as i32 - 1 },
            12 => Action::Scroll(next(7) as i32 - 3),
            13 => Action::Format(Format::ALL[next(Format::ALL.len())]),
            14 => [Action::ToggleTask, Action::ExitCodeBlock][next(2)].clone(),
            _ => Action::Move(motions[next(motions.len())], next(3) == 0),
        };
        if next(40) == 0 {
            e.set_mode([Mode::Live, Mode::Source, Mode::Reading][next(3)]);
        }
        e.apply(action.clone(), step * 100);
        let view = e.view();
        assert!(view.rows.len() <= 8, "after {action:?}");
        if let Some((x, y)) = view.cursor {
            assert!(x < 24 && y < 8, "cursor {x},{y} after {action:?}");
            // (Blanks may hang past the right edge; the caret is then drawn in the last cell.)
            let (_, col) = e.locate(e.selection().head, e.stick_end);
            if e.mode() != Mode::Reading && col < 23 {
                let hit = e.hit_at_cell(x, i32::from(y));
                let head = e.selection().head;
                assert_eq!(
                    hit.offset, head,
                    "step {step}: after {action:?} the caret at {head} is drawn at ({x}, {y})"
                );
            }
        }
        if step % 7 == 0 {
            assert_fresh(&mut e);
        }
    }
    e.set_mode(Mode::Live);
    for _ in 0..4000 {
        e.apply(Action::Undo, 0);
    }
    assert_eq!(e.text(), start);
    assert_fresh(&mut e);
}

#[test]
fn any_line_lays_out_in_every_form_and_width_without_losing_a_character() {
    let pieces = [
        "a",
        "b c",
        " ",
        "  ",
        "\t",
        "*",
        "**",
        "***",
        "_",
        "__",
        "~",
        "~~",
        "`",
        "``",
        "=",
        "==",
        "%%",
        "[",
        "]",
        "[[",
        "]]",
        "|",
        "(",
        ")",
        "](",
        "<",
        ">",
        "!",
        "#",
        "##",
        "-",
        "+",
        "1.",
        "10)",
        "[ ]",
        "[x]",
        "\\",
        "&amp;",
        "$",
        "日本",
        "é",
        "e\u{301}",
        "👍🏽",
        "http://x.y",
        "---",
        "```",
        "~~~",
    ];
    let mut seed = 0x1234_5678_9abc_def1u64;
    let mut next = |bound: usize| {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        (seed % bound as u64) as usize
    };
    for round in 0..4000 {
        let text: String = (0..next(14)).map(|_| pieces[next(pieces.len())]).collect();
        let mut carry = Carry::default();
        if round % 5 == 0 {
            carry = scan_line("```", carry).carry;
        }
        if round % 7 == 0 {
            carry = scan_line("- parent", carry).carry;
        }
        let record = scan_line(&text, carry);
        let spans = inline::spans(&text, record.kind, record.depth, round % 11 == 0);
        let len = text.chars().count() as u32;
        let prefix = match record.kind {
            LineKind::ListItem { .. } | LineKind::Task { .. } => inline::list_prefix_len(&text),
            LineKind::Quote => inline::quote_prefix_len(&text),
            _ => 0,
        };
        let info = LineInfo {
            kind: record.kind,
            spans: &spans,
            prefix,
            lang: None,
            links: &[],
            embed_rows: (round % 5) as u16,
            scale: 1,
        };
        for form in [Form::Source, Form::Revealed, Form::Rendered] {
            for width in [1usize, 2, 3, 7, 16, 40] {
                let layout = Layout::build(&text, &info, form, width);
                let label = format!("{text:?} as {:?}, {form:?} at {width}", record.kind);
                assert_eq!(layout.rows[0].start, 0, "{label}");
                let text_rows: Vec<_> = layout.rows.iter().filter(|row| !row.virt).collect();
                assert_eq!(text_rows.last().expect("a row").end, len, "{label}");
                for pair in text_rows.windows(2) {
                    assert_eq!(pair[0].end, pair[1].start, "{label}");
                }
                for row in 0..layout.rows.len() {
                    let mut x = 0;
                    for seg in layout.row_segs(row) {
                        assert!(seg.start <= seg.end && seg.end <= len, "{label}");
                        assert!(usize::from(seg.x) >= x, "{label}");
                        x = usize::from(seg.x) + usize::from(seg.width);
                    }
                    for col in 0..width + 3 {
                        let (offset, _) = layout.offset_at(row, col);
                        assert!(offset <= len, "{label}");
                    }
                    for offset in 0..=len {
                        layout.col_of(row, offset);
                        layout.row_of(offset, offset % 2 == 0);
                    }
                }
                // Source form draws every character of the line, in order.
                if form == Form::Source {
                    let drawn: String = (0..layout.rows.len())
                        .flat_map(|row| layout.row_segs(row).iter().map(|seg| seg.text.to_string()))
                        .collect();
                    let expected: String = text.chars().filter(|c| *c != '\t').collect();
                    assert_eq!(drawn.replace(' ', ""), expected.replace(' ', ""), "{label}");
                }
            }
        }
    }
}

/// Owner 2026-11-16: in a terminal that sizes text, `#` is three times the base size, `##`
/// twice, `###` the base size; the cursor, typing, motions and the pointer go through the same
/// layout, so each character of a sized heading is `scale` cells wide and the line `scale` rows
/// tall (its text row, then rows its characters cover).
#[test]
fn sized_headings_keep_the_cursor_and_the_pointer_on_their_characters() {
    let mut editor = editor("# Big\n## Mid\n### Small\nbody", 40, 20);
    editor.set_heading_scales([3, 2, 1, 1, 1, 1]);
    // Put the caret on the body line, so the headings are rendered (markers hidden).
    editor.set_selection(Selection::caret(at(&editor, "body")));
    let view = editor.view();
    let shape: Vec<(usize, usize, bool, u8)> =
        view.rows.iter().map(|row| (row.line, row.row, row.is_virtual(), row.layout.scale)).collect();
    // `# Big`: its row, two rows its characters cover, the rule under a first heading; `## Mid`:
    // its row and one more; `### Small` and the body: a row each.
    assert_eq!(
        shape[..8],
        [
            (0, 0, false, 3),
            (0, 1, true, 3),
            (0, 2, true, 3),
            (0, 3, true, 3),
            (1, 0, false, 2),
            (1, 1, true, 2),
            (2, 0, false, 1),
            (3, 0, false, 1),
        ]
    );
    // Every character of "Big" is three cells: B at 0, i at 3, g at 6.
    let segs = view.rows[0].segs();
    assert_eq!((segs[0].x, segs[0].width, &*segs[0].text), (0, 9, "Big"));
    // A click on the `i` (cells 3–5) puts the caret before it; on its right half, after it.
    click(&mut editor, 3, 0);
    assert_eq!(caret(&editor), at(&editor, "ig"));
    // Revealed now (the caret is on it): `# Big` at three times, the caret after `# B`.
    assert_eq!(editor.view().cursor, Some((9, 0)));
    // `# Big` revealed: `#` 0–2, the blank 3–5, `B` 6–8, `i` 9–11, `g` 12–14. The right
    // half of `i` is after it.
    click(&mut editor, 11, 0);
    assert_eq!(caret(&editor), at(&editor, "g\n"));
    // Typing on it: the caret moves three cells a character, and the line stays sized.
    editor.apply(Action::Insert('s'), 0);
    let view = editor.view();
    assert_eq!(view.rows[0].layout.scale, 3);
    assert_eq!(view.cursor, Some((15, 0)), "after `# Bis` of `# Bisg`");
    // On `## Mid`: two cells a character, its row is the fifth screen row (after 3 + the rule).
    editor.set_selection(Selection::caret(at(&editor, "Mid") + 1));
    assert_eq!(editor.view().cursor, Some((2 * 4, 4)), "after `## M`");
    // Too long to fit at three times in 40 cells (14 × 3 > 39): twice; and past that, once.
    let mut long = editor_with_scales("# Fourteen chars\nx", 40);
    assert_eq!(long.view().rows[0].layout.scale, 2);
    let mut longer = editor_with_scales("# Twenty-five characters!\nx", 40);
    assert_eq!(longer.view().rows[0].layout.scale, 1);
    // Source mode shows every heading at the base size.
    editor.set_mode(Mode::Source);
    assert!(editor.view().rows.iter().all(|row| row.layout.scale == 1));
    assert_fresh(&mut editor);
}

fn editor_with_scales(text: &str, width: u16) -> Editor {
    let mut editor = editor(text, width, 10);
    editor.set_heading_scales([3, 2, 1, 1, 1, 1]);
    let end = editor.len_chars();
    editor.set_selection(Selection::caret(end));
    editor
}
