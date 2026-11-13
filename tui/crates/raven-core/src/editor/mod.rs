//! The editor core (plan §4): a rope buffer, one selection in source offsets, soft wrap, a
//! transaction log, an incremental block scanner and the map between source offsets and screen
//! cells that cursor motion, selection painting and mouse hits all share.
//!
//! Nothing here knows about a terminal: the widget in `raven-tui` feeds [`Action`]s in and paints
//! the [`View`] that comes out, and the tests drive it the same way.

mod actions;
mod history;
pub mod scan;
mod view;
pub mod wrap;

use std::rc::Rc;

use ropey::Rope;

pub use history::GROUP_DELAY_MS;
use history::{Change, EditKind, History};
pub use scan::LineKind;
use scan::{Fence, LineRecord, scan_line};
pub use view::{View, ViewRow};
use wrap::Row;

/// The indent unit of `shared/notesEngine/src/listIndentExtension.ts` (`INDENT_UNIT`).
pub const INDENT_UNIT: &str = "    ";

/// A selection in char offsets. `anchor` stays put, `head` is where the caret is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub struct Selection {
    pub anchor: usize,
    pub head: usize,
}

impl Selection {
    pub fn caret(at: usize) -> Self {
        Self { anchor: at, head: at }
    }
    pub fn from(self) -> usize {
        self.anchor.min(self.head)
    }
    pub fn to(self) -> usize {
        self.anchor.max(self.head)
    }
    pub fn is_empty(self) -> bool {
        self.anchor == self.head
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Motion {
    Left,
    Right,
    Up,
    Down,
    WordLeft,
    WordRight,
    /// Start / end of the visual row, as Home and End do in the desktop editor.
    LineStart,
    LineEnd,
    DocStart,
    DocEnd,
    PageUp,
    PageDown,
}

/// Everything the editor can be asked to do. Screen coordinates are cells relative to the text
/// area; `y` may be outside it while dragging.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Action {
    Insert(char),
    Paste(String),
    Newline,
    Backspace,
    Delete,
    BackspaceWord,
    DeleteWord,
    Indent,
    Outdent,
    Move(Motion, bool),
    SelectAll,
    Undo,
    Redo,
    Copy,
    Cut,
    /// `count` is 1 for a click, 2 for a double click (word), 3 for a triple click (line).
    Click {
        x: u16,
        y: u16,
        count: u8,
        extend: bool,
    },
    Drag {
        x: u16,
        y: i32,
    },
    /// Wheel: positive scrolls down. The caret does not move.
    Scroll(i32),
}

/// What an action did.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Outcome {
    /// The document changed (autosave should be scheduled).
    pub changed: bool,
    /// Text to put on the system clipboard (copy and cut).
    pub clipboard: Option<String>,
}

/// A position in the wrapped document: a line and one of its visual rows.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Default)]
pub(crate) struct RowPos {
    pub line: usize,
    pub row: usize,
}

pub struct Editor {
    rope: Rope,
    sel: Selection,
    /// The caret sits at a soft-wrap boundary and belongs to the end of the upper row.
    stick_end: bool,
    /// The cell column vertical motion tries to keep.
    goal_col: Option<usize>,
    lines: Vec<LineRecord>,
    wraps: Vec<Option<Rc<[Row]>>>,
    words: usize,
    history: History,
    /// Closing brackets inserted automatically that still sit right after the caret, nearest last.
    pending_closers: Vec<char>,
    top: RowPos,
    width: u16,
    height: u16,
    revision: u64,
    last_rescan: usize,
}

impl Editor {
    /// Line breaks are normalised to `\n`, as CodeMirror does when it loads a document.
    pub fn new(text: &str) -> Self {
        let rope = Rope::from_str(&normalize_newlines(text));
        let count = rope.len_lines();
        let mut editor = Self {
            rope,
            sel: Selection::default(),
            stick_end: false,
            goal_col: None,
            lines: vec![LineRecord::default(); count],
            wraps: vec![None; count],
            words: 0,
            history: History::default(),
            pending_closers: Vec::new(),
            top: RowPos::default(),
            width: 80,
            height: 24,
            revision: 0,
            last_rescan: 0,
        };
        editor.rescan(0, count);
        editor
    }

    pub fn text(&self) -> String {
        self.rope.to_string()
    }
    pub fn rope(&self) -> &Rope {
        &self.rope
    }
    /// Bumps on every document change; the app compares it with the last saved value.
    pub fn revision(&self) -> u64 {
        self.revision
    }
    pub fn selection(&self) -> Selection {
        self.sel
    }
    pub fn len_chars(&self) -> usize {
        self.rope.len_chars()
    }
    pub fn line_count(&self) -> usize {
        self.rope.len_lines()
    }
    /// Words as the desktop status bar counts them, kept up to date per edited line.
    pub fn word_count(&self) -> usize {
        self.words
    }
    /// The desktop's "characters": UTF-16 code units.
    pub fn utf16_len(&self) -> usize {
        self.rope.len_utf16_cu()
    }
    pub fn line_kind(&self, line: usize) -> LineKind {
        self.lines[line].kind
    }
    /// Lines the last edit rescanned (the block scanner stops as soon as a record is unchanged).
    pub fn last_rescan(&self) -> usize {
        self.last_rescan
    }
    pub fn selected_text(&self) -> Option<String> {
        (!self.sel.is_empty()).then(|| self.rope.slice(self.sel.from()..self.sel.to()).to_string())
    }

    /// Place the caret (clamped), e.g. when a note is reopened.
    pub fn set_selection(&mut self, sel: Selection) {
        let len = self.rope.len_chars();
        self.sel = Selection { anchor: sel.anchor.min(len), head: sel.head.min(len) };
        self.after_motion(false);
        self.ensure_caret_visible();
    }

    /// The size of the text area in cells. Text wraps one cell short of it so the caret always
    /// has a cell of its own at the end of a full row.
    pub fn set_viewport(&mut self, width: u16, height: u16) {
        let (width, height) = (width.max(2), height.max(1));
        if width != self.width {
            self.wraps.iter_mut().for_each(|wrap| *wrap = None);
            self.top.row = 0;
        }
        let grew = (width, height) != (self.width, self.height);
        (self.width, self.height) = (width, height);
        if grew {
            self.ensure_caret_visible();
        }
    }

    // --- lines -----------------------------------------------------------------------------

    /// A line without its line break.
    pub(crate) fn line_text(&self, line: usize) -> String {
        let mut text: String = self.rope.line(line).chunks().collect();
        if text.ends_with('\n') {
            text.pop();
        }
        text
    }

    pub(crate) fn line_start(&self, line: usize) -> usize {
        self.rope.line_to_char(line)
    }

    /// Chars in the line, line break excluded.
    pub(crate) fn line_len(&self, line: usize) -> usize {
        let len = self.rope.line(line).len_chars();
        if line + 1 < self.rope.len_lines() { len - 1 } else { len }
    }

    pub(crate) fn char_at(&self, at: usize) -> Option<char> {
        (at < self.rope.len_chars()).then(|| self.rope.char(at))
    }

    fn wrap_width(&self) -> usize {
        (self.width as usize).saturating_sub(1).max(1)
    }

    /// The visual rows of a line, wrapped once per (line version, width).
    pub(crate) fn rows(&mut self, line: usize) -> Rc<[Row]> {
        if let Some(rows) = &self.wraps[line] {
            return Rc::clone(rows);
        }
        let rows: Rc<[Row]> = wrap::wrap_line(&self.line_text(line), self.wrap_width()).into();
        self.wraps[line] = Some(Rc::clone(&rows));
        rows
    }

    // --- changes ---------------------------------------------------------------------------

    /// Replace `remove` chars at `at` with `insert`; returns what was removed. The one place the
    /// rope changes: it keeps the per-line records and wrap cache in step.
    fn splice(&mut self, at: usize, remove: usize, insert: &str) -> String {
        let first = self.rope.char_to_line(at);
        let last = self.rope.char_to_line(at + remove);
        let removed = self.rope.slice(at..at + remove).to_string();
        if remove > 0 {
            self.rope.remove(at..at + remove);
        }
        if !insert.is_empty() {
            self.rope.insert(at, insert);
        }
        let fresh = 1 + insert.bytes().filter(|&b| b == b'\n').count();
        self.words -= self.lines[first..=last].iter().map(|record| record.words as usize).sum::<usize>();
        self.lines.splice(first..=last, std::iter::repeat_n(LineRecord::default(), fresh));
        self.wraps.splice(first..=last, std::iter::repeat_n(None, fresh));
        self.rescan(first, fresh);
        self.revision += 1;
        removed
    }

    /// Scan `fresh` lines from `first`, then keep going until a record equals its cached one.
    fn rescan(&mut self, first: usize, fresh: usize) {
        let mut fence = if first == 0 { Fence::NONE } else { self.lines[first - 1].fence_after };
        let mut scanned = 0;
        for line in first..self.lines.len() {
            let record = scan_line(&self.line_text(line), fence);
            scanned += 1;
            if line >= first + fresh && record == self.lines[line] {
                break;
            }
            self.words = self.words - self.lines[line].words as usize + record.words as usize;
            self.lines[line] = record;
            fence = record.fence_after;
        }
        self.last_rescan = scanned;
    }

    /// Apply replacements in order (each in the coordinates left by the one before), record them
    /// as one undo step and move the selection.
    fn edit(&mut self, changes: Vec<(usize, usize, String)>, after: Selection, kind: EditKind, now: u64) {
        let before = self.sel;
        let mut log = Vec::with_capacity(changes.len());
        for (at, remove, inserted) in changes {
            let removed = self.splice(at, remove, &inserted);
            log.push(Change { at, removed, inserted });
        }
        self.history.record(log, before, after, kind, now);
        self.sel = after;
        self.stick_end = false;
        self.goal_col = None;
    }

    /// Replace the selection (or insert at the caret) and leave the caret after the new text.
    fn replace_selection(&mut self, text: &str, kind: EditKind, now: u64) {
        let (from, to) = (self.sel.from(), self.sel.to());
        let after = Selection::caret(from + text.chars().count());
        self.edit(vec![(from, to - from, text.to_string())], after, kind, now);
    }

    fn undo(&mut self) {
        let Some(step) = self.history.take_undo() else { return };
        for change in step.changes.iter().rev() {
            self.splice(change.at, change.inserted.chars().count(), &change.removed);
        }
        self.sel = step.before;
    }

    fn redo(&mut self) {
        let Some(step) = self.history.take_redo() else { return };
        for change in &step.changes {
            self.splice(change.at, change.removed.chars().count(), &change.inserted);
        }
        self.sel = step.after;
    }

    /// Housekeeping after the caret moved without an edit.
    fn after_motion(&mut self, vertical: bool) {
        self.history.seal();
        self.pending_closers.clear();
        if !vertical {
            self.goal_col = None;
        }
    }
}

/// `\r\n` and lone `\r` become `\n`.
pub fn normalize_newlines(text: &str) -> String {
    if !text.contains('\r') {
        return text.to_string();
    }
    text.replace("\r\n", "\n").replace('\r', "\n")
}

#[cfg(test)]
mod tests;
