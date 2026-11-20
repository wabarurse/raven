//! The transaction log behind undo and redo. Typing and deleting are coalesced by kind and time,
//! so one undo removes a burst of typing rather than a character (CodeMirror's `newGroupDelay`).
//!
//! The editor page (v2 V5) groups steps the way vim does instead: the vim engine says where a
//! step begins ([`History::set_explicit`], [`History::begin_group`]) and time plays no part. A
//! history can be written to and read from an undo file ([`UndoHistory::to_file`]).

use serde::{Deserialize, Serialize};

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
#[derive(Clone, Debug, Serialize, Deserialize)]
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

/// How the next edits are grouped when the grouping is explicit.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Grouping {
    /// The next edit opens a step; the ones after it (until [`History::end_group`]) join it.
    New,
    /// The next edits join the step on top.
    Join,
}

#[derive(Default)]
pub(crate) struct History {
    undo: Vec<Transaction>,
    redo: Vec<Transaction>,
    /// False after a motion or an undo: the next edit starts a new step.
    open: bool,
    /// Steps are cut where the caller says (vim), not by kind and time.
    explicit: bool,
    /// While explicit: how the edits being made now are grouped (`None`: each its own step).
    group: Option<Grouping>,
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
        if self.explicit {
            let join = self.group == Some(Grouping::Join) && !self.undo.is_empty();
            if self.group.is_some() {
                self.group = Some(Grouping::Join);
            }
            if join && let Some(top) = self.undo.last_mut() {
                top.changes.extend(changes);
                top.after = after;
                top.time = now;
                return;
            }
            if self.undo.len() == MAX_STEPS {
                self.undo.remove(0);
            }
            self.undo.push(Transaction { changes, before, after, kind, time: now });
            return;
        }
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

    pub fn set_explicit(&mut self, on: bool) {
        self.explicit = on;
        self.group = None;
    }

    pub fn is_explicit(&self) -> bool {
        self.explicit
    }

    /// The edits until [`History::end_group`] are one step: a new one, or the one on top.
    pub fn begin_group(&mut self, group: Grouping) {
        self.group = Some(group);
    }

    pub fn end_group(&mut self) {
        self.group = None;
    }

    pub fn depth(&self) -> (usize, usize) {
        (self.undo.len(), self.redo.len())
    }

    /// The steps, for an undo file (grouping state left out).
    pub fn snapshot(&self) -> History {
        History { undo: self.undo.clone(), redo: self.redo.clone(), ..History::default() }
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

/// Steps an undo file keeps (plan §1.3).
pub const FILE_STEPS: usize = 1000;
/// The most an undo file may weigh; the oldest steps go first.
pub const FILE_BYTES: usize = 2 * 1024 * 1024;

#[derive(Serialize, Deserialize)]
struct FileStep {
    changes: Vec<Change>,
    before: (usize, usize),
    after: (usize, usize),
}

#[derive(Serialize, Deserialize)]
struct UndoFile {
    version: u32,
    /// FNV-1a of the text the history ends at, and its length in chars.
    hash: String,
    chars: usize,
    undo: Vec<FileStep>,
    redo: Vec<FileStep>,
}

/// FNV-1a over the UTF-8 bytes: stable across builds, unlike `std`'s hasher.
pub fn text_hash(text: &str) -> String {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for byte in text.bytes() {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(0x0000_0100_0000_01b3);
    }
    format!("{hash:016x}")
}

fn to_file_step(step: &Transaction) -> FileStep {
    FileStep {
        changes: step.changes.clone(),
        before: (step.before.anchor, step.before.head),
        after: (step.after.anchor, step.after.head),
    }
}

fn from_file_step(step: FileStep) -> Transaction {
    Transaction {
        changes: step.changes,
        before: Selection { anchor: step.before.0, head: step.before.1 },
        after: Selection { anchor: step.after.0, head: step.after.1 },
        kind: EditKind::Other,
        time: 0,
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

    /// The undo file's bytes (vim's undofile): the newest [`FILE_STEPS`] steps, and fewer when
    /// they weigh more than [`FILE_BYTES`]. `None` when there is nothing to keep.
    pub fn to_file(&self) -> Option<Vec<u8>> {
        if self.history.is_empty() {
            return None;
        }
        let undo = &self.history.undo;
        let redo = &self.history.redo;
        let mut skip = undo.len().saturating_sub(FILE_STEPS);
        let redo_keep = redo.len().min(FILE_STEPS.saturating_sub(undo.len() - skip));
        loop {
            let file = UndoFile {
                version: 1,
                hash: text_hash(&self.text),
                chars: self.text.chars().count(),
                undo: undo[skip..].iter().map(to_file_step).collect(),
                redo: redo[redo.len() - redo_keep..].iter().map(to_file_step).collect(),
            };
            let bytes = serde_json::to_vec(&file).ok()?;
            if bytes.len() <= FILE_BYTES || skip >= undo.len() {
                return (bytes.len() <= FILE_BYTES).then_some(bytes);
            }
            skip += (undo.len() - skip).div_ceil(4);
        }
    }

    /// Reads an undo file for `text`: `None` when the file is damaged or was written for other
    /// text (the note changed elsewhere since).
    pub fn from_file(bytes: &[u8], text: &str) -> Option<Self> {
        let file: UndoFile = serde_json::from_slice(bytes).ok()?;
        let text = super::normalize_newlines(text);
        if file.version != 1 || file.hash != text_hash(&text) || file.chars != text.chars().count() {
            return None;
        }
        let history = History {
            undo: file.undo.into_iter().map(from_file_step).collect(),
            redo: file.redo.into_iter().map(from_file_step).collect(),
            ..History::default()
        };
        Some(Self { history, text })
    }

    /// Steps to undo and to redo.
    pub fn depth(&self) -> (usize, usize) {
        self.history.depth()
    }
}
