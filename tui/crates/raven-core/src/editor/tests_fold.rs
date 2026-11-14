//! Folding (E12): what folds, as `@codemirror/lang-markdown` offers it, and how folds behave
//! (`foldState`, `foldCode`, `unfoldCode`, `foldAll`, `unfoldAll`, the gutter).

use super::*;

fn editor(text: &str) -> Editor {
    let mut editor = Editor::new(text);
    editor.set_viewport(40, 20);
    editor.set_mode(Mode::Source);
    editor
}

fn rows(editor: &mut Editor) -> Vec<String> {
    editor
        .view()
        .rows
        .iter()
        .map(|row| {
            let mut text = row.text();
            if row.folded {
                text.push_str(" …");
            }
            text
        })
        .collect()
}

/// The lines a fold on `line` would hide, by number, or `None`.
fn hides(editor: &mut Editor, line: usize) -> Option<(usize, usize)> {
    let (from, to) = editor.foldable(line)?;
    Some((editor.rope().char_to_line(from) + 1, editor.rope().char_to_line(to)))
}

const DOC: &str =
    "# One\n\npara\n\n## Two\n\n- item\n    - child\n\n  more of item\n- next\n\n# Three\n\nend\n";

#[test]
fn a_heading_folds_its_section_without_the_blank_lines_after_it() {
    let mut editor = editor(DOC);
    assert_eq!(hides(&mut editor, 0), Some((1, 10)), "# One: up to # Three, blank lines left out");
    assert_eq!(hides(&mut editor, 4), Some((5, 10)), "## Two: up to the next heading of level 2 or above");
    assert_eq!(hides(&mut editor, 12), Some((13, 14)));
    // Nothing under it: nothing to fold.
    assert_eq!(hides(&mut editor_with("# Lone\n\n"), 0), None);
}

#[test]
fn list_items_quotes_code_tables_and_long_paragraphs_fold() {
    let mut editor = editor(DOC);
    assert_eq!(hides(&mut editor, 6), Some((7, 9)), "an item with its nested lines");
    assert_eq!(hides(&mut editor, 7), None, "an item with nothing under it");
    assert_eq!(hides(&mut editor, 10), None);
    assert_eq!(hides(&mut editor, 2), None, "a paragraph of one line");

    let mut editor =
        editor_with("> a\n> b\n\n```js\nx\n```\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\none\ntwo\nthree\n");
    assert_eq!(hides(&mut editor, 0), Some((1, 1)));
    assert_eq!(hides(&mut editor, 1), None, "only where the quote starts");
    assert_eq!(hides(&mut editor, 3), Some((4, 5)), "a code block, closing fence included");
    assert_eq!(hides(&mut editor, 4), None);
    assert_eq!(hides(&mut editor, 7), Some((8, 9)), "a table from its header");
    assert_eq!(hides(&mut editor, 8), None);
    assert_eq!(hides(&mut editor, 11), Some((12, 13)), "a paragraph of three lines");
    assert_eq!(hides(&mut editor, 12), None);
}

fn editor_with(text: &str) -> Editor {
    editor(text)
}

#[test]
fn a_fold_hides_its_lines_and_shows_an_ellipsis() {
    let mut editor = editor(DOC);
    editor.set_selection(Selection::caret(4)); // in "# One"
    assert!(editor.fold_at_caret());
    assert_eq!(rows(&mut editor), ["# One …", "", "# Three", "", "end", ""]);
    assert_eq!(editor.fold_mark(0), Some(true));
    assert!(editor.unfold_at_caret());
    assert_eq!(rows(&mut editor).len(), 16);
    assert!(!editor.unfold_at_caret(), "nothing left to unfold");
}

#[test]
fn the_caret_steps_over_a_fold_and_never_rests_inside_it() {
    let mut editor = editor(DOC);
    editor.set_selection(Selection::caret(5)); // the end of "# One"
    editor.fold_at_caret();
    let three = DOC.find("# Three").unwrap();
    // ↓ skips the hidden lines: the blank line after the fold, then "# Three".
    editor.apply(Action::Move(Motion::Down, false), 0);
    assert_eq!(editor.selection().head, three - 1);
    editor.apply(Action::Move(Motion::Up, false), 0);
    assert_eq!(editor.selection().head, 5);
    // → from the end of the first line goes past the fold; ← comes back to it.
    let end = editor.folds()[0].1;
    editor.apply(Action::Move(Motion::Right, false), 0);
    assert_eq!(editor.selection().head, end + 1);
    editor.apply(Action::Move(Motion::Left, false), 0);
    assert_eq!(editor.selection().head, 5);
    assert_eq!(editor.folds().len(), 1, "stepping around a fold keeps it");
}

#[test]
fn the_caret_arriving_inside_a_fold_unfolds_it() {
    let mut editor = editor(DOC);
    editor.set_selection(Selection::caret(0));
    editor.fold_at_caret();
    editor.set_selection(Selection::caret(DOC.find("para").unwrap()));
    assert!(editor.folds().is_empty());
    // A find match or a link to a heading inside does the same.
    editor.set_selection(Selection::caret(0));
    editor.fold_at_caret();
    editor.jump(DOC.find("## Two").unwrap());
    assert!(editor.folds().is_empty());
}

#[test]
fn folds_move_with_edits_and_a_deletion_into_one_removes_it() {
    let mut editor = editor(DOC);
    editor.set_selection(Selection::caret(DOC.find("## Two").unwrap()));
    editor.fold_at_caret();
    let before = editor.folds()[0];
    // Typing above moves the fold along.
    editor.set_selection(Selection::caret(0));
    editor.apply(Action::Insert('x'), 0);
    assert_eq!(editor.folds(), [(before.0 + 1, before.1 + 1)]);
    // Typing at the end of the folded line keeps the fold behind the new text.
    let end = before.0 + 1;
    editor.set_selection(Selection::caret(end));
    editor.apply(Action::Insert('!'), 0);
    assert_eq!(editor.folds(), [(end + 1, before.1 + 2)]);
    // Undo and redo keep it in step too.
    editor.apply(Action::Undo, 0);
    assert_eq!(editor.folds(), [(end, before.1 + 1)]);
    // A deletion that reaches into the fold removes it.
    editor.set_selection(Selection { anchor: end - 2, head: end + 3 });
    editor.apply(Action::Backspace, 0);
    assert!(editor.folds().is_empty());
}

#[test]
fn fold_all_folds_the_outermost_and_unfold_all_opens_everything() {
    let mut editor = editor(DOC);
    editor.set_selection(Selection::caret(DOC.find("para").unwrap()));
    assert!(editor.fold_all());
    assert_eq!(editor.folds().len(), 2, "# One and # Three; ## Two is inside # One");
    assert_eq!(editor.selection().head, 5, "the caret left the hidden lines");
    assert_eq!(rows(&mut editor), ["# One …", "", "# Three …", ""]);
    assert!(editor.unfold_all());
    assert!(editor.folds().is_empty());
    assert!(!editor.unfold_all());
}

#[test]
fn the_gutter_marks_folded_lines_and_the_foldable_caret_line() {
    let mut editor = editor(DOC);
    editor.set_selection(Selection::caret(DOC.find("- item").unwrap()));
    let marks = |editor: &mut Editor| -> Vec<(usize, bool)> {
        editor.view().rows.iter().filter_map(|row| row.fold.map(|mark| (row.line, mark))).collect()
    };
    assert_eq!(marks(&mut editor), []);
    assert_eq!(editor.fold_mark(6), Some(false), "foldable, not marked until folded");
    assert!(editor.toggle_fold(0));
    assert_eq!(marks(&mut editor), [(0, true)]);
    assert!(editor.toggle_fold(0));
    assert!(editor.folds().is_empty());
    assert!(!editor.toggle_fold(2), "a line that cannot fold");
}

#[test]
fn scrolling_and_the_last_line_respect_folds() {
    let text = format!("# Top\n{}# Tail\n{}end", "body\n".repeat(50), "end\n".repeat(29));
    let mut editor = editor(&text);
    editor.set_viewport(40, 10);
    editor.set_selection(Selection::caret(0));
    editor.fold_at_caret();
    editor.apply(Action::Move(Motion::DocEnd, false), 0);
    assert!(editor.folds().len() == 1, "the end of the document is past the fold");
    editor.set_selection(Selection::caret(text.find("# Tail").unwrap()));
    editor.fold_at_caret();
    // The whole note is two rows now: no scrolling past them.
    editor.apply(Action::Scroll(5), 0);
    assert_eq!(rows(&mut editor), ["# Top …", "# Tail …"]);
    // Ctrl-End lands at the end of the last shown line.
    editor.apply(Action::Move(Motion::DocEnd, false), 0);
    assert_eq!(editor.selection().head, text.find("# Tail").unwrap() + 6);
}
