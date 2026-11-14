//! The transaction log behind undo and redo. Typing and deleting are coalesced by kind and time,
//! so one undo removes a burst of typing rather than a character (CodeMirror's `newGroupDelay`).

use super::Selection;

/// Edits of the same kind made within this many milliseconds join one undo step.
pub const GROUP_DELAY_MS: u64 = 500;
/// Undo steps kept per note.
const MAX_STEPS: usize = 4096;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum EditKind {
    Type,
    Backspace,
    DeleteForward,
    /// Paste, cut, indent, newline, bracket wrap: always its own step.
    Other,
}

/// One replacement, in the coordinates of the document at the moment it was applied.
#[derive(Clone, Debug)]
pub(crate) struct Change {
    pub at: usize,
    pub removed: String,
    pub inserted: String,
}

#[derive(Clone, Debug)]
pub(crate) struct Transaction {
    pub changes: Vec<Change>,
    pub before: Selection,
    pub after: Selection,
    kind: EditKind,
    time: u64,
}

#[derive(Default)]
pub(crate) struct History {
    undo: Vec<Transaction>,
    redo: Vec<Transaction>,
    /// False after a motion or an undo: the next edit starts a new step.
    open: bool,
}

impl History {
    pub fn record(
        &mut self,
        changes: Vec<Change>,
        before: Selection,
        after: Selection,
        kind: EditKind,
        now: u64,
    ) {
        self.redo.clear();
        if let Some(top) = self.undo.last_mut()
            && self.open
            && kind != EditKind::Other
            && top.kind == kind
            && top.after == before
            && now.saturating_sub(top.time) <= GROUP_DELAY_MS
        {
            top.changes.extend(changes);
            top.after = after;
            top.time = now;
            return;
        }
        if self.undo.len() == MAX_STEPS {
            self.undo.remove(0);
        }
        self.undo.push(Transaction { changes, before, after, kind, time: now });
        self.open = true;
    }

    pub fn is_empty(&self) -> bool {
        self.undo.is_empty() && self.redo.is_empty()
    }

    /// The caret moved without an edit: whatever comes next is a new step.
    pub fn seal(&mut self) {
        self.open = false;
    }

    pub fn take_undo(&mut self) -> Option<Transaction> {
        self.open = false;
        let step = self.undo.pop()?;
        self.redo.push(step.clone());
        Some(step)
    }

    pub fn take_redo(&mut self) -> Option<Transaction> {
        self.open = false;
        let step = self.redo.pop()?;
        self.undo.push(step.clone());
        Some(step)
    }
}

/// A note's undo history, taken out of its editor when the note leaves a pane and handed to the
/// next editor that shows the same text (a tab switched away from and back, W1): undo is per
/// note, as each desktop tab keeps its CodeMirror state.
pub struct UndoHistory {
    pub(crate) history: History,
    /// The text the history ends at: a history only fits the document it was recorded on.
    pub(crate) text: String,
}

impl UndoHistory {
    /// Whether there is anything to undo or redo.
    pub fn is_empty(&self) -> bool {
        self.history.is_empty()
    }
}
