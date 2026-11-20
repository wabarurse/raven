//! The editor as the vim engine's buffer (v2 V5): vim keys edit it, its history is the engine's
//! undo (explicit grouping), and that history goes to and comes back from an undo file.

use super::*;
use crate::vim::{Buffer, MemoryClipboard, Vim, parse_keys};

fn vim_editor(text: &str) -> (Editor, Vim) {
    let mut editor = Editor::new(text);
    editor.set_explicit_undo(true);
    (editor, Vim::new(Box::new(MemoryClipboard::default())))
}

fn keys(vim: &mut Vim, editor: &mut Editor, notation: &str) {
    vim.feed_keys(editor, &parse_keys(notation));
}

#[test]
fn vim_keys_edit_the_editor_and_undo_by_vims_steps() {
    let (mut editor, mut vim) = vim_editor("one\ntwo");
    keys(&mut vim, &mut editor, "Afoo<CR>bar<Esc>");
    assert_eq!(editor.text(), "onefoo\nbar\ntwo");
    assert_eq!(editor.history_depth(), (1, 0), "an insert session is one step");
    keys(&mut vim, &mut editor, "ddp.");
    assert_eq!(editor.history_depth(), (4, 0));
    keys(&mut vim, &mut editor, "uuuu");
    assert_eq!(editor.text(), "one\ntwo");
    keys(&mut vim, &mut editor, "<C-r><C-r><C-r><C-r>");
    assert_eq!(editor.text(), "onefoo\ntwo\nbar\nbar");
    // An edit the host makes inside an insert session joins it.
    keys(&mut vim, &mut editor, "Gi");
    let group = match vim.host_group() {
        crate::vim::Group::New => Grouping::New,
        crate::vim::Group::Join => Grouping::Join,
    };
    editor.begin_group(group);
    editor.set_selection(Selection::caret(editor.len_chars()));
    editor.apply(Action::Insert('!'), 0);
    editor.end_group();
    keys(&mut vim, &mut editor, "x<Esc>");
    let depth = editor.history_depth().0;
    keys(&mut vim, &mut editor, "u");
    assert_eq!(editor.history_depth().0, depth - 1, "the host's `!` and the engine's `x`: one step");
}

#[test]
fn the_history_round_trips_through_an_undo_file_only_for_its_own_text() {
    let (mut editor, mut vim) = vim_editor("a");
    keys(&mut vim, &mut editor, "A b<Esc>A c<Esc>u");
    let bytes = editor.history_file().expect("there is a history");
    let text = editor.text();
    let mut fresh = Editor::new(&text);
    fresh.set_explicit_undo(true);
    let history = UndoHistory::from_file(&bytes, &text).expect("it fits the text");
    assert_eq!(history.depth(), (1, 1));
    assert!(fresh.adopt_history(history));
    assert!(Buffer::redo(&mut fresh).is_some_and(|step| !step.changes.is_empty()));
    assert_eq!(fresh.text(), "a b c");
    Buffer::undo(&mut fresh);
    Buffer::undo(&mut fresh);
    assert_eq!(fresh.text(), "a");
    assert!(UndoHistory::from_file(&bytes, "other text").is_none(), "written for other text");
    assert!(UndoHistory::from_file(b"not json", &text).is_none());
}

#[test]
fn an_undo_file_keeps_the_newest_steps_within_its_caps() {
    let (mut editor, mut vim) = vim_editor("");
    for _ in 0..(FILE_STEPS + 50) {
        keys(&mut vim, &mut editor, "ax<Esc>");
    }
    let _ = &mut vim;
    let bytes = editor.history_file().expect("a history");
    let history = UndoHistory::from_file(&bytes, &editor.text()).expect("fits");
    assert_eq!(history.depth().0, FILE_STEPS);
    // A history heavier than the byte cap keeps fewer, newest, steps.
    let (mut editor, _) = vim_editor("");
    let big = "y".repeat(100_000);
    for _ in 0..40 {
        let at = editor.len_chars();
        let edit = crate::vim::Edit::new(at, 0, format!("\n{big}"));
        Buffer::apply(
            &mut editor,
            crate::vim::Transaction { edits: vec![edit], group: crate::vim::Group::New, cursor: at },
        );
    }
    let bytes = editor.history_file().expect("a history");
    assert!(bytes.len() <= FILE_BYTES);
    let history = UndoHistory::from_file(&bytes, &editor.text()).expect("fits");
    assert!(history.depth().0 < 40 && history.depth().0 > 0, "{:?}", history.depth());
}

#[test]
fn without_cell_editing_a_table_is_source_as_a_whole() {
    let mut editor = Editor::new("| a | b |\n| --- | --- |\n| 1 | 2 |\n\nafter");
    editor.set_viewport(60, 20);
    editor.set_cell_editing(false);
    editor.set_selection(Selection::caret(2));
    let rows: Vec<String> = editor.view().rows.iter().map(|row| row.text()).collect();
    assert_eq!(rows[..3], ["| a | b |", "| --- | --- |", "| 1 | 2 |"]);
    assert_eq!(
        editor.aligned_table_at(0).map(|(_, _, text)| text).as_deref(),
        Some("| a   | b   |\n| --- | --- |\n| 1   | 2   |")
    );
    assert_eq!(editor.table_cell_step(2, true), Some(6), "Tab: the next cell");
    assert_eq!(editor.table_cell_step(6, false), Some(2));
    assert_eq!(editor.table_end(0), Some((33, 2)));
}
