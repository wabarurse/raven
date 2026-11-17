use super::scan::{Carry, scan_line};
use super::*;
use crate::text;

/// An editor in source mode, which is what these tests are about; live preview and reading have
/// their own in `tests_live.rs`.
fn editor(text: &str, width: u16, height: u16) -> Editor {
    let mut editor = Editor::new(text);
    editor.set_mode(Mode::Source);
    editor.set_viewport(width, height);
    editor
}

fn type_str(editor: &mut Editor, text: &str, now: u64) {
    for c in text.chars() {
        if c == '\n' {
            editor.apply(Action::Newline, now);
        } else {
            editor.apply(Action::Insert(c), now);
        }
    }
}

fn mv(editor: &mut Editor, motion: Motion) {
    editor.apply(Action::Move(motion, false), 0);
}

fn select(editor: &mut Editor, motion: Motion) {
    editor.apply(Action::Move(motion, true), 0);
}

fn caret(editor: &Editor) -> usize {
    assert!(editor.selection().is_empty(), "expected a caret, got {:?}", editor.selection());
    editor.selection().head
}

/// Every cache must equal what a from-scratch pass computes.
fn assert_consistent(editor: &Editor) {
    let content = editor.text();
    assert_eq!(editor.lines.len(), editor.rope.len_lines());
    assert_eq!(editor.layouts.len(), editor.lines.len());
    assert_eq!(editor.code.len(), editor.lines.len());
    assert_eq!(editor.word_count(), text::word_count(&content));
    assert_eq!(editor.utf16_len(), text::utf16_len(&content));
    let mut carry = Carry::default();
    for (index, line) in content.split('\n').enumerate() {
        let record = scan_line(line, carry);
        assert_eq!(editor.lines[index], record, "line {index}: {line:?}");
        carry = record.carry;
    }
    assert!(editor.selection().to() <= editor.len_chars());
}

#[test]
fn typing_builds_the_document_and_counts_words() {
    let mut e = editor("", 40, 10);
    type_str(&mut e, "# Title\n\nhello  world", 0);
    assert_eq!(e.text(), "# Title\n\nhello  world");
    assert_eq!(e.word_count(), 4);
    assert_eq!(e.utf16_len(), 21);
    assert_eq!(e.line_kind(0), LineKind::Heading(1));
    assert_eq!(e.line_kind(1), LineKind::Blank);
    assert_eq!(e.line_kind(2), LineKind::Paragraph);
    assert_consistent(&e);
}

#[test]
fn line_breaks_are_normalised_on_load_and_paste() {
    let mut e = editor("a\r\nb\rc", 40, 10);
    assert_eq!(e.text(), "a\nb\nc");
    mv(&mut e, Motion::DocEnd);
    assert!(e.apply(Action::Paste("\r\nd\re".into()), 0).changed);
    assert_eq!(e.text(), "a\nb\nc\nd\ne");
    assert_eq!(e.line_count(), 5);
    assert_consistent(&e);
}

#[test]
fn a_burst_of_typing_is_one_undo_step_and_a_pause_starts_another() {
    let mut e = editor("", 40, 10);
    type_str(&mut e, "abc", 0);
    type_str(&mut e, "def", GROUP_DELAY_MS + 1);
    assert_eq!(e.text(), "abcdef");
    e.apply(Action::Undo, 2000);
    assert_eq!(e.text(), "abc");
    assert_eq!(caret(&e), 3);
    e.apply(Action::Undo, 2000);
    assert_eq!(e.text(), "");
    e.apply(Action::Undo, 2000); // nothing left
    assert_eq!(e.text(), "");
    e.apply(Action::Redo, 2000);
    e.apply(Action::Redo, 2000);
    assert_eq!(e.text(), "abcdef");
    assert_eq!(caret(&e), 6);
    e.apply(Action::Redo, 2000);
    assert_eq!(e.text(), "abcdef");
    assert_consistent(&e);
}

#[test]
fn a_history_moves_to_a_fresh_editor_on_the_same_text_and_only_there() {
    let mut e = editor("", 40, 10);
    type_str(&mut e, "one", 0);
    type_str(&mut e, " two", GROUP_DELAY_MS + 1);
    e.apply(Action::Undo, 2000);
    let taken = e.take_history();
    assert!(!taken.is_empty());
    // A note opened again on what was saved: undo and redo carry on where they were.
    let mut back = editor("one", 40, 10);
    assert!(back.adopt_history(taken));
    back.apply(Action::Redo, 3000);
    assert_eq!(back.text(), "one two");
    back.apply(Action::Undo, 3000);
    back.apply(Action::Undo, 3000);
    assert_eq!(back.text(), "");
    assert_consistent(&back);
    // Text that changed meanwhile (a pull) does not take a history recorded on other text.
    let mut e = editor("", 40, 10);
    type_str(&mut e, "mine", 0);
    let mut pulled = editor("theirs", 40, 10);
    assert!(!pulled.adopt_history(e.take_history()));
    pulled.apply(Action::Undo, 0);
    assert_eq!(pulled.text(), "theirs");
}

#[test]
fn a_caret_move_or_a_different_kind_of_edit_splits_undo_steps() {
    let mut e = editor("", 40, 10);
    type_str(&mut e, "ab", 0);
    mv(&mut e, Motion::Left);
    type_str(&mut e, "X", 0);
    assert_eq!(e.text(), "aXb");
    e.apply(Action::Undo, 0);
    assert_eq!(e.text(), "ab");
    e.apply(Action::Undo, 0);
    assert_eq!(e.text(), "");

    let mut e = editor("", 40, 10);
    type_str(&mut e, "abcd", 0);
    e.apply(Action::Backspace, 0);
    e.apply(Action::Backspace, 0);
    assert_eq!(e.text(), "ab");
    e.apply(Action::Undo, 0); // both backspaces
    assert_eq!(e.text(), "abcd");
    e.apply(Action::Undo, 0);
    assert_eq!(e.text(), "");
}

#[test]
fn a_new_edit_after_undo_drops_the_redo_stack() {
    let mut e = editor("", 40, 10);
    type_str(&mut e, "one", 0);
    e.apply(Action::Undo, 0);
    type_str(&mut e, "two", 0);
    e.apply(Action::Redo, 0);
    assert_eq!(e.text(), "two");
}

#[test]
fn brackets_close_step_over_and_delete_as_a_pair() {
    let mut e = editor("", 40, 10);
    type_str(&mut e, "(", 0);
    assert_eq!((e.text().as_str(), caret(&e)), ("()", 1));
    type_str(&mut e, "a[", 0);
    assert_eq!((e.text().as_str(), caret(&e)), ("(a[])", 3));
    type_str(&mut e, "])", 0);
    assert_eq!((e.text().as_str(), caret(&e)), ("(a[])", 5));
    // A closer typed by hand in front of an existing one is inserted, not skipped.
    let mut e = editor("()", 40, 10);
    e.set_selection(Selection::caret(1));
    type_str(&mut e, ")", 0);
    assert_eq!(e.text(), "())");
    // Backspace inside an empty pair removes both.
    let mut e = editor("", 40, 10);
    type_str(&mut e, "{", 0);
    e.apply(Action::Backspace, 0);
    assert_eq!(e.text(), "");
    // No pair in front of a word character.
    let mut e = editor("word", 40, 10);
    type_str(&mut e, "(", 0);
    assert_eq!(e.text(), "(word");
}

#[test]
fn quotes_pair_except_inside_a_word_and_an_opener_wraps_a_selection() {
    let mut e = editor("", 40, 10);
    type_str(&mut e, "don't \"", 0);
    assert_eq!(e.text(), "don't \"\"");
    type_str(&mut e, "hi\"", 0);
    assert_eq!((e.text().as_str(), caret(&e)), ("don't \"hi\"", 10));

    let mut e = editor("some words", 40, 10);
    e.set_selection(Selection { anchor: 5, head: 10 });
    type_str(&mut e, "[", 0);
    assert_eq!(e.text(), "some [words]");
    assert_eq!(e.selection(), Selection { anchor: 6, head: 11 });
    e.apply(Action::Undo, 0);
    assert_eq!(e.text(), "some words");
    assert_eq!(e.selection(), Selection { anchor: 5, head: 10 });
}

#[test]
fn enter_keeps_indentation_and_backspace_removes_an_indent_stop() {
    let mut e = editor("    item", 40, 10);
    mv(&mut e, Motion::DocEnd);
    e.apply(Action::Newline, 0);
    assert_eq!(e.text(), "    item\n    ");
    e.apply(Action::Backspace, 0);
    assert_eq!(e.text(), "    item\n");
    let mut e = editor("      x", 40, 10);
    e.set_selection(Selection::caret(6));
    e.apply(Action::Backspace, 0);
    assert_eq!(e.text(), "    x");
    e.apply(Action::Backspace, 0);
    assert_eq!(e.text(), "x");
}

#[test]
fn tab_and_shift_tab_follow_the_list_indent_extension() {
    // Plain line: the unit replaces the selection.
    let mut e = editor("plain", 40, 10);
    e.set_selection(Selection::caret(2));
    e.apply(Action::Indent, 0);
    assert_eq!((e.text().as_str(), caret(&e)), ("pl    ain", 6));
    // List line: the line is nested, the caret keeps its place in the text.
    let mut e = editor("- item", 40, 10);
    e.set_selection(Selection::caret(4));
    e.apply(Action::Indent, 0);
    assert_eq!((e.text().as_str(), caret(&e)), ("    - item", 8));
    e.apply(Action::Outdent, 0);
    assert_eq!((e.text().as_str(), caret(&e)), ("- item", 4));
    e.apply(Action::Outdent, 0); // nothing to remove: no change, no undo step
    assert_eq!(e.text(), "- item");
    // Multi-line selection: every touched line moves.
    let mut e = editor("a\n  b\n\tc\nd", 40, 10);
    e.set_selection(Selection { anchor: 0, head: 8 });
    e.apply(Action::Indent, 0);
    assert_eq!(e.text(), "    a\n      b\n    \tc\nd");
    assert_eq!(e.selection(), Selection { anchor: 4, head: 20 });
    e.apply(Action::Undo, 0);
    assert_eq!(e.text(), "a\n  b\n\tc\nd");
    e.apply(Action::Outdent, 0);
    assert_eq!(e.text(), "a\nb\nc\nd");
    assert_eq!(e.selection(), Selection { anchor: 0, head: 5 });
    assert_consistent(&e);
}

#[test]
fn up_and_down_move_by_visual_row_and_keep_the_column() {
    // Width 11 wraps at 10 cells: "aaaa bbbb " / "cccc dddd " / "eeee", then "x", then a long line.
    let mut e = editor("aaaa bbbb cccc dddd eeee\nx\n0123456789abcdef", 11, 10);
    e.set_selection(Selection::caret(7)); // row 0, column 7
    mv(&mut e, Motion::Down);
    assert_eq!(caret(&e), 17); // row 1, column 7
    mv(&mut e, Motion::Down);
    assert_eq!(caret(&e), 24); // row 2 is "eeee": clamped to its end
    mv(&mut e, Motion::Down);
    assert_eq!(caret(&e), 26); // "x" is shorter still
    mv(&mut e, Motion::Down);
    assert_eq!(caret(&e), 27 + 7); // the column comes back on a long row
    mv(&mut e, Motion::Down);
    assert_eq!(caret(&e), 27 + 10 + 6); // second row of the hard-wrapped line, clamped
    mv(&mut e, Motion::Down);
    assert_eq!(caret(&e), e.len_chars()); // last row: to the end
    for _ in 0..5 {
        mv(&mut e, Motion::Up);
    }
    assert_eq!(caret(&e), 7);
    mv(&mut e, Motion::Up);
    assert_eq!(caret(&e), 0); // first row: to the start
}

#[test]
fn home_and_end_work_on_the_visual_row() {
    let mut e = editor("abcdefghijklmnopqrstuvwxyz", 11, 10); // rows of 10
    e.set_selection(Selection::caret(13));
    mv(&mut e, Motion::LineEnd);
    assert_eq!(caret(&e), 20);
    // The caret is drawn at the end of the row it came from, not at the start of the next.
    assert_eq!(e.view().cursor, Some((10, 1)));
    mv(&mut e, Motion::LineStart);
    assert_eq!(caret(&e), 10);
    assert_eq!(e.view().cursor, Some((0, 1)));
    mv(&mut e, Motion::Right);
    mv(&mut e, Motion::LineEnd);
    mv(&mut e, Motion::Right);
    assert_eq!(e.view().cursor, Some((1, 2)));
    select(&mut e, Motion::DocStart);
    assert_eq!(e.selection(), Selection { anchor: 21, head: 0 });
}

#[test]
fn word_motions_follow_codemirror_groups() {
    let mut e = editor("foo  bar.baz\nnext", 40, 10);
    let mut stops = vec![];
    for _ in 0..7 {
        mv(&mut e, Motion::WordRight);
        stops.push(caret(&e));
    }
    assert_eq!(stops, [3, 8, 9, 12, 13, 17, 17]);
    let mut stops = vec![];
    for _ in 0..6 {
        mv(&mut e, Motion::WordLeft);
        stops.push(caret(&e));
    }
    assert_eq!(stops, [13, 12, 9, 8, 5, 0]);
    e.set_selection(Selection::caret(8));
    e.apply(Action::BackspaceWord, 0);
    assert_eq!(e.text(), "foo  .baz\nnext");
    e.apply(Action::DeleteWord, 0);
    assert_eq!(e.text(), "foo  baz\nnext");
}

#[test]
fn arrows_collapse_a_selection_and_graphemes_move_as_one() {
    let mut e = editor("abcdef", 40, 10);
    e.set_selection(Selection { anchor: 1, head: 4 });
    mv(&mut e, Motion::Left);
    assert_eq!(caret(&e), 1);
    e.set_selection(Selection { anchor: 4, head: 1 });
    mv(&mut e, Motion::Right);
    assert_eq!(caret(&e), 4);

    let family = "👨‍👩‍👧";
    let mut e = editor(&format!("a{family}e\u{301}b"), 40, 10);
    mv(&mut e, Motion::Right);
    mv(&mut e, Motion::Right);
    assert_eq!(caret(&e), 1 + family.chars().count());
    mv(&mut e, Motion::Right);
    assert_eq!(caret(&e), 3 + family.chars().count());
    e.apply(Action::Backspace, 0);
    e.apply(Action::Backspace, 0);
    assert_eq!(e.text(), "ab");
    e.apply(Action::Delete, 0);
    assert_eq!(e.text(), "a");
}

#[test]
fn copy_and_cut_take_the_selection_or_the_whole_line() {
    let mut e = editor("one\ntwo\nthree", 40, 10);
    e.set_selection(Selection { anchor: 4, head: 6 });
    let copied = e.apply(Action::Copy, 0);
    assert_eq!(copied, Outcome { changed: false, clipboard: Some("tw".into()), ..Outcome::default() });
    let cut = e.apply(Action::Cut, 0);
    assert_eq!(cut, Outcome { changed: true, clipboard: Some("tw".into()), ..Outcome::default() });
    assert_eq!(e.text(), "one\no\nthree");
    // Nothing selected: the line and its break.
    let cut = e.apply(Action::Cut, 0);
    assert_eq!(cut.clipboard.as_deref(), Some("o\n"));
    assert_eq!(e.text(), "one\nthree");
    e.apply(Action::Paste("o\n".into()), 0);
    assert_eq!(e.text(), "one\no\nthree");
    e.apply(Action::SelectAll, 0);
    assert_eq!(e.selected_text().as_deref(), Some("one\no\nthree"));
    e.apply(Action::Insert('x'), 0);
    assert_eq!(e.text(), "x");
    assert_consistent(&e);
}

#[test]
fn the_view_paints_selection_cells_and_a_selected_line_break() {
    let mut e = editor("abc\n\ndef", 20, 5);
    e.set_selection(Selection { anchor: 1, head: 6 });
    let view = e.view();
    let cells: Vec<_> = view.rows.iter().map(|row| (row.text(), row.selected)).collect();
    let expected = [("abc", Some((1, 4))), ("", Some((0, 1))), ("def", Some((0, 1)))];
    assert_eq!(cells, expected.map(|(text, selected)| (text.to_owned(), selected)));
    assert_eq!(view.cursor, Some((1, 2)));
    // Wrapped rows: the selection runs across the soft break without an extra cell.
    let mut e = editor("aaaa bbbb cccc", 9, 5); // rows "aaaa " / "bbbb " / "cccc"
    e.set_selection(Selection { anchor: 2, head: 12 });
    let cells: Vec<_> = e.view().rows.iter().map(|row| row.selected).collect();
    assert_eq!(cells, [Some((2, 5)), Some((0, 5)), Some((0, 2))]);
}

#[test]
fn the_viewport_follows_the_caret_and_the_wheel_leaves_it_alone() {
    let doc: String = (0..100).map(|i| format!("line {i}\n")).collect();
    let mut e = editor(&doc, 20, 10);
    assert_eq!(e.view().rows[0].text(), "line 0");
    for _ in 0..25 {
        mv(&mut e, Motion::Down);
    }
    let view = e.view();
    assert_eq!(view.rows[9].text(), "line 25");
    assert_eq!(view.cursor, Some((0, 9)));
    e.apply(Action::Scroll(30), 0);
    let view = e.view();
    assert_eq!(view.rows[0].text(), "line 46");
    assert_eq!(view.cursor, None);
    assert_eq!(caret(&e), doc.find("line 25").unwrap());
    // Typing brings the caret back into view.
    e.apply(Action::Insert('!'), 0);
    assert_eq!(e.view().rows[0].text(), "!line 25");
    // The wheel stops at the last full screen (the document ends with an empty line).
    e.apply(Action::Scroll(1000), 0);
    let view = e.view();
    assert_eq!(view.rows.len(), 10);
    assert_eq!(view.rows[8].text(), "line 99");
    assert_eq!(view.rows[9].text(), "");
    e.apply(Action::Scroll(-1000), 0);
    assert_eq!(e.view().rows[0].text(), "line 0");
    mv(&mut e, Motion::PageDown);
    assert_eq!(e.view().cursor.map(|(_, y)| y), Some(9));
    mv(&mut e, Motion::DocEnd);
    mv(&mut e, Motion::PageUp);
    assert_eq!(e.view().rows.len(), 10);
}

#[test]
fn clicks_place_the_caret_and_select_words_and_lines() {
    let mut e = editor("hello wide world\nsecond line", 40, 5);
    e.apply(Action::Click { x: 8, y: 0, count: 1, extend: false }, 0);
    assert_eq!(caret(&e), 8);
    e.apply(Action::Click { x: 3, y: 1, count: 1, extend: true }, 0);
    assert_eq!(e.selection(), Selection { anchor: 8, head: 20 });
    e.apply(Action::Click { x: 8, y: 0, count: 2, extend: false }, 0);
    assert_eq!(e.selected_text().as_deref(), Some("wide"));
    e.apply(Action::Click { x: 8, y: 0, count: 3, extend: false }, 0);
    assert_eq!(e.selected_text().as_deref(), Some("hello wide world\n"));
    // Past the end of a line: its end. Below the last line: the end of the document.
    e.apply(Action::Click { x: 39, y: 0, count: 1, extend: false }, 0);
    assert_eq!(caret(&e), 16);
    e.apply(Action::Click { x: 2, y: 4, count: 1, extend: false }, 0);
    assert_eq!(caret(&e), e.len_chars());
}

#[test]
fn dragging_selects_and_scrolls_at_the_edges() {
    let doc: String = (0..50).map(|i| format!("row {i}\n")).collect();
    let mut e = editor(&doc, 20, 5);
    e.apply(Action::Click { x: 1, y: 1, count: 1, extend: false }, 0);
    e.apply(Action::Drag { x: 3, y: 3 }, 0);
    assert_eq!(e.selected_text().as_deref(), Some("ow 1\nrow 2\nrow"));
    e.apply(Action::Drag { x: 3, y: 5 }, 0); // below the viewport: scroll one row
    assert_eq!(e.view().rows[0].text(), "row 1");
    assert_eq!(e.selected_text().as_deref(), Some("ow 1\nrow 2\nrow 3\nrow 4\nrow"));
    e.apply(Action::Drag { x: 0, y: -1 }, 0);
    e.apply(Action::Drag { x: 0, y: -1 }, 0);
    assert_eq!(e.view().rows[0].text(), "row 0");
    assert_eq!(e.selection(), Selection { anchor: 7, head: 0 });
}

#[test]
fn a_click_at_the_end_of_a_wrapped_row_stays_on_that_row() {
    let mut e = editor("abcdefghijklmnopqrstuvwxyz", 11, 5);
    e.apply(Action::Click { x: 10, y: 0, count: 1, extend: false }, 0);
    assert_eq!(caret(&e), 10);
    assert_eq!(e.view().cursor, Some((10, 0)));
    e.apply(Action::Click { x: 0, y: 1, count: 1, extend: false }, 0);
    assert_eq!(caret(&e), 10);
    assert_eq!(e.view().cursor, Some((0, 1)));
}

#[test]
fn resizing_rewraps_and_keeps_the_caret_in_view() {
    let doc = "word ".repeat(200);
    let mut e = editor(&doc, 81, 10);
    mv(&mut e, Motion::DocEnd);
    assert!(e.view().cursor.is_some());
    e.set_viewport(21, 4);
    let view = e.view();
    assert_eq!(view.rows.len(), 4);
    assert!(view.cursor.is_some());
    assert!(view.rows.iter().all(|row| row.text().chars().count() <= 21));
    e.set_viewport(200, 60);
    assert_eq!(e.view().rows.len(), 5);
}

#[test]
fn an_edit_rescans_only_until_the_records_match_again() {
    let doc: String = (0..10_000).map(|i| format!("line {i} of the note\n")).collect();
    let mut e = editor(&doc, 100, 40);
    e.set_selection(Selection::caret(doc.len() / 2));
    e.apply(Action::Insert('x'), 0);
    assert!(e.last_rescan() <= 2, "rescanned {} lines", e.last_rescan());
    // Opening a fence changes every line below it; closing it right after restores them.
    e.set_selection(Selection::caret(0));
    e.apply(Action::Paste("```\n".into()), 0);
    assert!(e.last_rescan() > 10_000);
    assert_eq!(e.line_kind(5000), LineKind::FenceBody);
    e.apply(Action::Paste("```\n".into()), 0);
    assert_eq!(e.line_kind(5000), LineKind::Paragraph);
    assert_consistent(&e);
}

#[test]
fn random_edits_keep_every_cache_consistent_and_undo_restores_the_start() {
    let start = "# heading\n\n- [ ] task one\n```\ncode\n```\nsome plain text here\n";
    let mut e = editor(start, 24, 6);
    let mut seed = 0x2545_f491_4f6c_dd1du64;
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
    let pieces = ["a", " ", "\n", "```\n", "- ", "#", "日本", "\t", "x y z", "(", "\"", "é"];
    for step in 0..3000u64 {
        let action = match next(14) {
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
                y: next(6) as u16,
                count: 1 + next(3) as u8,
                extend: next(2) == 0,
            },
            11 => Action::Drag { x: next(24) as u16, y: next(9) as i32 - 1 },
            12 => Action::Scroll(next(7) as i32 - 3),
            _ => Action::Move(motions[next(motions.len())], next(3) == 0),
        };
        e.apply(action.clone(), step * 100);
        assert_consistent(&e);
        let view = e.view();
        assert!(view.rows.len() <= 6, "after {action:?}");
        if let Some((x, y)) = view.cursor {
            assert!(x < 24 && y < 6, "cursor {x},{y} after {action:?}");
        }
    }
    for _ in 0..4000 {
        e.apply(Action::Undo, 0);
    }
    assert_eq!(e.text(), start);
    assert_consistent(&e);
}
