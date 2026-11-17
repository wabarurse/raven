//! Replacing a range from outside the keyboard: the text a refine wrote, and the text a revert
//! puts back (`applyRefined` / `revertRefined` in `NoteScreen.svelte`, which dispatch one change
//! to CodeMirror). Offsets are chars, like every offset of the editor.

use super::history::EditKind;
use super::{Editor, Selection};

impl Editor {
    /// The lines `from..to` touches, as a range from the first line's start to the last line's
    /// end (its line break left out) — `doc.lineAt(from).from .. doc.lineAt(to).to`.
    pub fn whole_lines(&self, from: usize, to: usize) -> (usize, usize) {
        let len = self.rope.len_chars();
        let first = self.rope.char_to_line(from.min(len));
        let last = self.rope.char_to_line(to.min(len));
        (self.line_start(first), self.line_start(last) + self.line_len(last))
    }

    /// The line an offset is on.
    pub fn line_of(&self, offset: usize) -> usize {
        self.rope.char_to_line(offset.min(self.rope.len_chars()))
    }

    /// The text of `from..to`; empty when the range does not fit the document.
    pub fn text_of(&self, from: usize, to: usize) -> String {
        if from > to || to > self.rope.len_chars() {
            return String::new();
        }
        self.rope.slice(from..to).to_string()
    }

    /// Replaces `from..to` with `text` as one undo step, in any mode (a note being read does
    /// not take keys, but a refine that was started on it still lands). The caret and the
    /// selection stay with the text around them, the way CodeMirror maps a selection through a
    /// change. `false`, and nothing done, when the range does not fit the document.
    pub fn replace_range(&mut self, from: usize, to: usize, text: &str, now_ms: u64) -> bool {
        if from > to || to > self.rope.len_chars() {
            return false;
        }
        let text = super::normalize_newlines(text);
        let inserted = text.chars().count();
        let map = |at: usize| {
            if at <= from {
                at
            } else if at >= to {
                at - (to - from) + inserted
            } else {
                from + inserted
            }
        };
        let after = Selection { anchor: map(self.sel.anchor), head: map(self.sel.head) };
        self.pending_closers.clear();
        self.history.seal();
        self.edit(vec![(from, to - from, text)], after, EditKind::Other, now_ms);
        self.history.seal();
        self.ensure_caret_visible();
        self.refresh_find();
        true
    }
}

#[cfg(test)]
mod tests {
    use super::super::{Action, Mode, Motion};
    use super::*;

    fn editor(text: &str) -> Editor {
        let mut editor = Editor::new(text);
        editor.set_viewport(40, 10);
        editor
    }

    #[test]
    fn a_range_grows_to_whole_lines() {
        let editor = editor("keep this line\nmilk eggs bread\nlast");
        assert_eq!(editor.whole_lines(20, 22), (15, 30));
        assert_eq!(editor.whole_lines(3, 20), (0, 30));
        assert_eq!(editor.whole_lines(31, 35), (31, 35));
        assert_eq!(editor.text_of(15, 30), "milk eggs bread");
        assert_eq!(editor.text_of(15, 99), "");
        assert_eq!((editor.line_of(0), editor.line_of(15), editor.line_of(999)), (0, 1, 2));
    }

    #[test]
    fn a_replacement_is_one_undo_step_and_the_caret_stays_with_its_text() {
        let mut editor = editor("keep this line\nmilk eggs bread\nlast");
        editor.apply(Action::Move(Motion::DocEnd, false), 0);
        editor.apply(Action::Insert('!'), 0);
        let revision = editor.revision();
        assert!(editor.replace_range(15, 30, "- milk\n- eggs\n- bread", 10));
        assert_eq!(editor.text(), "keep this line\n- milk\n- eggs\n- bread\nlast!");
        assert!(editor.revision() > revision);
        // The caret was after the range: it is still at the end of "last!".
        assert_eq!(editor.selection(), Selection::caret(editor.len_chars()));
        // Typing afterwards is its own step; one undo takes back the typing, the next the
        // replacement, the next the "!" from before it.
        editor.apply(Action::Insert('?'), 20);
        editor.apply(Action::Undo, 30);
        assert_eq!(editor.text(), "keep this line\n- milk\n- eggs\n- bread\nlast!");
        editor.apply(Action::Undo, 30);
        assert_eq!(editor.text(), "keep this line\nmilk eggs bread\nlast!");
        editor.apply(Action::Undo, 30);
        assert_eq!(editor.text(), "keep this line\nmilk eggs bread\nlast");
    }

    #[test]
    fn a_caret_inside_the_range_ends_up_after_the_new_text_and_reading_mode_does_not_refuse() {
        let mut editor = editor("one two three");
        editor.set_selection(Selection::caret(5));
        editor.set_mode(Mode::Reading);
        assert!(editor.replace_range(0, 13, "1\r\n2", 0));
        assert_eq!(editor.text(), "1\n2");
        assert_eq!(editor.selection(), Selection::caret(3));
        assert!(!editor.replace_range(2, 9, "x", 0), "a range past the end is refused");
        assert!(!editor.replace_range(2, 1, "x", 0));
        assert_eq!(editor.text(), "1\n2");
    }
}
