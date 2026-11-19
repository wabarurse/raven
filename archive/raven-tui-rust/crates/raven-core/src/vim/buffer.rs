//! What the engine edits. The engine never owns the text: it reads a [`Buffer`]'s rope and hands
//! it [`Transaction`]s — the replacements `Editor::edit` already takes, `(at, remove, insert)` in
//! char offsets, applied in order — plus where each undo step starts ([`Group`]). Undo and redo
//! are the buffer's, so one history serves vim keys, refine, sync pulls and autosave alike.
//!
//! [`TextBuffer`] is a buffer of its own (a rope and a linear history) for tests, the golden and
//! any host without an editor. The editor page (V5) implements the trait over `Editor`.

use ropey::Rope;

/// One replacement: `remove` chars at `at` become `insert`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Edit {
    pub at: usize,
    pub remove: usize,
    pub insert: String,
}

impl Edit {
    pub fn new(at: usize, remove: usize, insert: impl Into<String>) -> Self {
        Self { at, remove, insert: insert.into() }
    }
}

/// Whether a transaction opens a new undo step or joins the one before it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Group {
    /// The first change of a command: `u` stops here.
    New,
    /// More of the same command: the rest of an insert session, a `.` repeat, a macro, `:s`.
    Join,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Transaction {
    pub edits: Vec<Edit>,
    pub group: Group,
    /// Where the cursor was when the step began (vim's `uh_cursor`), as a char offset into the
    /// text before the step. Kept with a new step; ignored on a join.
    pub cursor: usize,
}

/// One replacement as it was applied, with the text it removed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Change {
    pub at: usize,
    pub removed: String,
    pub inserted: String,
}

/// An undone or redone step: its changes in the order they were first applied, and the cursor
/// the step began with. The engine places the cursor from these the way vim does.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Undone {
    pub changes: Vec<Change>,
    pub cursor: usize,
}

pub trait Buffer {
    fn rope(&self) -> &Rope;
    fn apply(&mut self, tx: Transaction);
    fn undo(&mut self) -> Option<Undone>;
    fn redo(&mut self) -> Option<Undone>;
}

/// Undo steps kept (vim's `undolevels` default; plan §1.3 caps a note at 1 000).
pub const MAX_STEPS: usize = 1000;

#[derive(Clone, Debug)]
struct Step {
    changes: Vec<Change>,
    cursor: usize,
}

/// A rope with vim's linear undo history.
#[derive(Clone, Debug, Default)]
pub struct TextBuffer {
    rope: Rope,
    undo: Vec<Step>,
    redo: Vec<Step>,
}

impl TextBuffer {
    pub fn new(text: &str) -> Self {
        Self { rope: Rope::from_str(text), undo: Vec::new(), redo: Vec::new() }
    }

    pub fn text(&self) -> String {
        self.rope.to_string()
    }

    /// Undo steps available.
    pub fn undo_depth(&self) -> usize {
        self.undo.len()
    }

    pub fn redo_depth(&self) -> usize {
        self.redo.len()
    }

    fn splice(&mut self, at: usize, remove: usize, insert: &str) -> String {
        let at = at.min(self.rope.len_chars());
        let end = (at + remove).min(self.rope.len_chars());
        let removed = self.rope.slice(at..end).to_string();
        self.rope.remove(at..end);
        self.rope.insert(at, insert);
        removed
    }
}

impl Buffer for TextBuffer {
    fn rope(&self) -> &Rope {
        &self.rope
    }

    fn apply(&mut self, tx: Transaction) {
        let mut changes = Vec::with_capacity(tx.edits.len());
        for edit in tx.edits {
            let removed = self.splice(edit.at, edit.remove, &edit.insert);
            if removed.is_empty() && edit.insert.is_empty() {
                continue;
            }
            changes.push(Change { at: edit.at, removed, inserted: edit.insert });
        }
        self.redo.clear();
        match (tx.group, self.undo.last_mut()) {
            (Group::Join, Some(step)) => step.changes.extend(changes),
            _ => {
                if self.undo.len() == MAX_STEPS {
                    self.undo.remove(0);
                }
                self.undo.push(Step { changes, cursor: tx.cursor });
            }
        }
    }

    fn undo(&mut self) -> Option<Undone> {
        let step = self.undo.pop()?;
        for change in step.changes.iter().rev() {
            self.splice(change.at, change.inserted.chars().count(), &change.removed);
        }
        let undone = Undone { changes: step.changes.clone(), cursor: step.cursor };
        self.redo.push(step);
        Some(undone)
    }

    fn redo(&mut self) -> Option<Undone> {
        let step = self.redo.pop()?;
        for change in &step.changes {
            self.splice(change.at, change.removed.chars().count(), &change.inserted);
        }
        let redone = Undone { changes: step.changes.clone(), cursor: step.cursor };
        self.undo.push(step);
        Some(redone)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tx(edits: Vec<Edit>, group: Group) -> Transaction {
        Transaction { edits, group, cursor: 0 }
    }

    #[test]
    fn joined_transactions_undo_as_one_step() {
        let mut buf = TextBuffer::new("abc");
        buf.apply(tx(vec![Edit::new(0, 1, "")], Group::New));
        buf.apply(tx(vec![Edit::new(0, 0, "xy")], Group::Join));
        buf.apply(tx(vec![Edit::new(4, 0, "!")], Group::New));
        assert_eq!(buf.text(), "xybc!");
        assert_eq!(buf.undo_depth(), 2);
        buf.undo();
        assert_eq!(buf.text(), "xybc");
        buf.undo();
        assert_eq!(buf.text(), "abc");
        assert!(buf.undo().is_none());
        buf.redo();
        assert_eq!(buf.text(), "xybc");
        buf.redo();
        assert_eq!(buf.text(), "xybc!");
        assert!(buf.redo().is_none());
    }

    #[test]
    fn a_new_change_drops_the_redo_steps() {
        let mut buf = TextBuffer::new("abc");
        buf.apply(tx(vec![Edit::new(0, 1, "")], Group::New));
        buf.undo();
        buf.apply(tx(vec![Edit::new(3, 0, "d")], Group::New));
        assert!(buf.redo().is_none());
        assert_eq!(buf.text(), "abcd");
    }

    #[test]
    fn history_is_capped() {
        let mut buf = TextBuffer::new("");
        for _ in 0..MAX_STEPS + 5 {
            buf.apply(tx(vec![Edit::new(0, 0, "x")], Group::New));
        }
        assert_eq!(buf.undo_depth(), MAX_STEPS);
    }
}
