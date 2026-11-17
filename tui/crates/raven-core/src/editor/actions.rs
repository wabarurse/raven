//! What each [`Action`] does. The behaviours follow the desktop editor: CodeMirror's default
//! commands, `closeBrackets`, `listIndentExtension.ts` for Tab and Shift-Tab, and the markdown
//! and formatting commands in `markup.rs` and `format.rs`.

use unicode_segmentation::UnicodeSegmentation;

use super::history::EditKind;
use super::scan::is_list_line;
use super::{
    Action, Editor, Follow, INDENT_UNIT, Mode, Motion, Outcome, Selection, inline, normalize_newlines,
};

/// `closeBrackets` defaults: these open a pair…
fn closer_for(open: char) -> Option<char> {
    match open {
        '(' => Some(')'),
        '[' => Some(']'),
        '{' => Some('}'),
        '\'' => Some('\''),
        '"' => Some('"'),
        _ => None,
    }
}

/// …and a pair is only opened in front of whitespace, the end, or one of these.
const CLOSE_BEFORE: &str = ")]}:;>";

#[derive(Clone, Copy, PartialEq, Eq)]
enum Category {
    Word,
    Space,
    Other,
}

/// CodeMirror's default `charCategorizer`.
fn categorize(c: char) -> Category {
    if c.is_whitespace() {
        Category::Space
    } else if c.is_alphanumeric() || c == '_' {
        Category::Word
    } else {
        Category::Other
    }
}

impl Action {
    /// Whether the action changes the document (and so does nothing while a note is being read).
    pub fn edits(&self) -> bool {
        !matches!(
            self,
            Action::Move(..)
                | Action::SelectAll
                | Action::Copy
                | Action::Click { .. }
                | Action::Drag { .. }
                | Action::Scroll(_)
        )
    }
}

impl Editor {
    /// Run one action. `now_ms` is any monotonic clock; it only groups undo steps.
    pub fn apply(&mut self, action: Action, now_ms: u64) -> Outcome {
        let revision = self.revision;
        let mut clipboard = None;
        let mut pasted = None;
        let mut keep_view = false;
        let reading = self.mode == Mode::Reading;
        if reading && action.edits() {
            return Outcome::default();
        }
        // Whether the closing fence may be added behind a freshly typed ``` (`maybeAutoCloseFence`
        // runs after every change the user makes, not after undo and redo).
        let may_close_fence = !matches!(action, Action::Undo | Action::Redo | Action::Click { .. });
        // A table's cell answers for itself while the caret is in it (E14).
        if self.table_action(&action, now_ms) {
            self.ensure_caret_visible();
            self.refresh_find();
            return Outcome { changed: self.revision != revision, ..Outcome::default() };
        }
        let forward = matches!(
            action,
            Action::Move(
                Motion::Right | Motion::Down | Motion::WordRight | Motion::PageDown | Motion::LineEnd,
                _
            )
        );
        let moves = matches!(action, Action::Move(_, false));
        // Where a drag started, when that is inside a table's cell.
        let drag_from = matches!(action, Action::Drag { .. })
            .then(|| self.editing_cell().map(|_| self.sel.anchor))
            .flatten();
        let mut clicked = None;
        match action {
            Action::Insert(c) => self.insert_char(c, now_ms),
            Action::Paste(text) => {
                self.pending_closers.clear();
                pasted = self.paste_app_link(&text, now_ms);
                if pasted.is_none() && !text.is_empty() {
                    self.replace_selection(&normalize_newlines(&text), EditKind::Other, now_ms);
                }
            }
            Action::Newline | Action::SoftBreak => {
                self.pending_closers.clear();
                if !self.newline_continue_markup(now_ms) {
                    self.newline_and_indent(now_ms);
                }
            }
            Action::Format(format) => self.format(format, now_ms),
            Action::ToggleTask => self.toggle_task(now_ms),
            Action::ExitCodeBlock => {
                self.exit_code_block(now_ms);
            }
            Action::Backspace => self.backspace(now_ms),
            Action::Delete => {
                self.pending_closers.clear();
                if self.sel.is_empty() {
                    let to = self.step(self.sel.head, true);
                    self.delete_range(self.sel.head, to, EditKind::DeleteForward, now_ms);
                } else {
                    self.replace_selection("", EditKind::Other, now_ms);
                }
            }
            Action::BackspaceWord => {
                self.pending_closers.clear();
                if self.sel.is_empty() {
                    let from = self.word_step(self.sel.head, false);
                    self.delete_range(from, self.sel.head, EditKind::Other, now_ms);
                } else {
                    self.replace_selection("", EditKind::Other, now_ms);
                }
            }
            Action::DeleteWord => {
                self.pending_closers.clear();
                if self.sel.is_empty() {
                    let to = self.word_step(self.sel.head, true);
                    self.delete_range(self.sel.head, to, EditKind::Other, now_ms);
                } else {
                    self.replace_selection("", EditKind::Other, now_ms);
                }
            }
            Action::Indent => self.indent(now_ms),
            Action::Outdent => self.outdent(now_ms),
            // A note being read has no caret: the motion keys scroll it, Shift still selects.
            Action::Move(motion, false) if reading => {
                let page = i32::from(self.height.max(2)) - 1;
                match motion {
                    Motion::Up => self.scroll_by(-1),
                    Motion::Down => self.scroll_by(1),
                    Motion::PageUp => self.scroll_by(-page),
                    Motion::PageDown => self.scroll_by(page),
                    Motion::DocStart => self.scroll_by(i32::MIN + 1),
                    Motion::DocEnd => self.scroll_by(i32::MAX),
                    _ => {}
                }
                keep_view = true;
            }
            Action::Move(motion, extend) => self.move_caret(motion, extend),
            Action::SelectAll => {
                self.sel = Selection { anchor: 0, head: self.rope.len_chars() };
                self.stick_end = false;
                self.after_motion(false);
                keep_view = true;
            }
            Action::Undo => {
                self.undo();
                self.after_motion(false);
                self.stick_end = false;
            }
            Action::Redo => {
                self.redo();
                self.after_motion(false);
                self.stick_end = false;
            }
            Action::Copy => {
                clipboard = Some(self.clipboard_text());
                keep_view = true;
            }
            Action::Cut => {
                self.pending_closers.clear();
                clipboard = Some(self.clipboard_text());
                if self.sel.is_empty() {
                    // CodeMirror cuts the whole line when nothing is selected.
                    let line = self.rope.char_to_line(self.sel.head);
                    let start = self.line_start(line);
                    let end = (start + self.line_len(line) + 1).min(self.rope.len_chars());
                    self.delete_range(start, end, EditKind::Other, now_ms);
                } else {
                    self.replace_selection("", EditKind::Other, now_ms);
                }
            }
            Action::Click { x, y, count, extend } => {
                let hit = self.hit_at_cell(x, i32::from(y));
                // Whatever the click count: two quick clicks on a box are two toggles.
                if let Some((checked, from, to)) = hit.checkbox
                    && !extend
                {
                    // A click on a task box flips it and leaves the caret where it was (E5).
                    self.flip_checkbox(checked, from, to, now_ms);
                    self.refresh_find();
                    return Outcome { changed: true, ..Outcome::default() };
                }
                // K8: the title of a note embed opens the note; the rest of its block ignores
                // the click.
                if let Some(embed) = hit.embed.filter(|_| !extend) {
                    let follow = embed.map(|id| Follow::Note { id, offset: None });
                    return Outcome { follow, ..Outcome::default() };
                }
                // A click on a rendered link follows it; the caret stays (K3, K5).
                if let Some(link) = hit.link.as_ref().filter(|_| !extend && count == 1) {
                    return Outcome { follow: Some(self.follow(link)), ..Outcome::default() };
                }
                let (at, sticks) = (hit.offset, hit.sticks);
                keep_view = reading;
                self.sel = match count {
                    1 if extend => Selection { anchor: self.sel.anchor, head: at },
                    1 => Selection::caret(at),
                    2 => self.word_around(at),
                    _ => {
                        let line = self.rope.char_to_line(at);
                        let start = self.line_start(line);
                        Selection {
                            anchor: start,
                            head: (start + self.line_len(line) + 1).min(self.rope.len_chars()),
                        }
                    }
                };
                self.stick_end = sticks && count == 1;
                self.after_motion(false);
                clicked = (count > 1).then_some(at);
            }
            Action::Drag { x, y } => {
                // Dragging past an edge scrolls one row towards it, then selects to that row.
                if y < 0 {
                    self.scroll_by(-1);
                } else if y >= i32::from(self.height) {
                    self.scroll_by(1);
                }
                let hit = self.hit_at_cell(x, y.clamp(0, i32::from(self.height) - 1));
                self.sel.head = hit.offset;
                self.stick_end = hit.sticks;
                self.after_motion(false);
                keep_view = true;
            }
            Action::Scroll(rows) => {
                self.scroll_by(rows);
                keep_view = true;
            }
        }
        if self.revision != revision && may_close_fence {
            self.auto_close_fence(now_ms);
        }
        if moves && !reading {
            self.snap_into_cell(forward);
        }
        if let Some(anchor) = clicked.or(drag_from) {
            self.keep_in_cell(anchor);
        }
        if !keep_view {
            self.ensure_caret_visible();
        }
        self.refresh_find();
        Outcome { changed: self.revision != revision, clipboard, follow: None, pasted }
    }

    /// `insertNewlineAndIndent` outside any markup: the new line keeps the indentation of the
    /// one it was split from, and a line that held nothing but indentation gives it up.
    fn newline_and_indent(&mut self, now: u64) {
        let (from, to) = (self.sel.from(), self.sel.to());
        let line = self.rope.char_to_line(from);
        let start = self.line_start(line);
        let chars: Vec<char> = self.line_text(line).chars().collect();
        let col = from - start;
        let indent: String = chars.iter().take_while(|c| matches!(c, ' ' | '\t')).collect();
        let mut delete_from = from;
        if col > 0 && col < 100 && chars[..col].iter().all(|c| c.is_whitespace()) {
            delete_from = start;
        }
        let mut delete_to = to;
        if self.rope.char_to_line(to) == line {
            let end = start + chars.len();
            while delete_to < end && chars[delete_to - start].is_whitespace() {
                delete_to += 1;
            }
        }
        let insert = format!("\n{indent}");
        let after = Selection::caret(delete_from + insert.chars().count());
        self.edit(vec![(delete_from, delete_to - delete_from, insert)], after, EditKind::Other, now);
    }

    // --- typing ----------------------------------------------------------------------------

    fn insert_char(&mut self, c: char, now: u64) {
        let sel = self.sel;
        let closer = closer_for(c);
        if !sel.is_empty() {
            self.pending_closers.clear();
            if let Some(close) = closer {
                // Typing an opening bracket over a selection wraps it.
                let after = Selection { anchor: sel.anchor + 1, head: sel.head + 1 };
                let changes = vec![(sel.to(), 0, close.to_string()), (sel.from(), 0, c.to_string())];
                self.edit(changes, after, EditKind::Other, now);
            } else {
                self.replace_selection(&c.to_string(), EditKind::Type, now);
            }
            return;
        }
        let next = self.char_at(sel.head);
        if self.pending_closers.last() == Some(&c) && next == Some(c) {
            // Typing the closer that was inserted for you steps over it.
            self.pending_closers.pop();
            self.sel = Selection::caret(sel.head + 1);
            self.stick_end = false;
            self.goal_col = None;
            return;
        }
        if let Some(close) = closer {
            let prev = sel.head.checked_sub(1).and_then(|at| self.char_at(at));
            let room = next.is_none_or(|n| n.is_whitespace() || CLOSE_BEFORE.contains(n));
            let quote_in_word = close == c && prev.is_some_and(|p| categorize(p) == Category::Word);
            if room && !quote_in_word {
                let pair: String = [c, close].iter().collect();
                self.edit(vec![(sel.head, 0, pair)], Selection::caret(sel.head + 1), EditKind::Type, now);
                self.pending_closers.push(close);
                return;
            }
        }
        self.replace_selection(&c.to_string(), EditKind::Type, now);
    }

    fn backspace(&mut self, now: u64) {
        if !self.sel.is_empty() {
            self.pending_closers.clear();
            self.replace_selection("", EditKind::Other, now);
            return;
        }
        let head = self.sel.head;
        if head == 0 {
            return;
        }
        if self.delete_markup_backward(now) {
            return;
        }
        let prev = self.char_at(head - 1);
        // Between an empty pair: both go (`deleteBracketPair`).
        if let Some(close) = prev.and_then(closer_for)
            && self.char_at(head) == Some(close)
        {
            if self.pending_closers.last() == Some(&close) {
                self.pending_closers.pop();
            }
            self.edit(
                vec![(head - 1, 2, String::new())],
                Selection::caret(head - 1),
                EditKind::Backspace,
                now,
            );
            return;
        }
        // In leading spaces: back to the previous indent stop.
        let line = self.rope.char_to_line(head);
        let col = head - self.line_start(line);
        let from = if col > 0 && self.line_text(line).chars().take(col).all(|c| c == ' ') {
            head - ((col - 1) % INDENT_UNIT.len() + 1)
        } else {
            self.step(head, false)
        };
        self.delete_range(from, head, EditKind::Backspace, now);
    }

    pub(super) fn delete_range(&mut self, from: usize, to: usize, kind: EditKind, now: u64) {
        if from < to {
            self.edit(vec![(from, to - from, String::new())], Selection::caret(from), kind, now);
        }
    }

    /// Tab, as `indentListItemOrInsertTab`: on a plain single line the unit replaces the
    /// selection; on a list line or a multi-line selection every touched line is indented.
    fn indent(&mut self, now: u64) {
        self.pending_closers.clear();
        let sel = self.sel;
        let first = self.rope.char_to_line(sel.from());
        let last = self.rope.char_to_line(sel.to());
        if first == last && !is_list_line(&self.line_text(first)) {
            self.replace_selection(INDENT_UNIT, EditKind::Other, now);
            return;
        }
        let unit = INDENT_UNIT.len();
        let mut after = sel;
        let mut changes = Vec::new();
        // Bottom to top, so each insertion's offset is still valid when it is applied.
        for line in (first..=last).rev() {
            let start = self.line_start(line);
            changes.push((start, 0, INDENT_UNIT.to_string()));
            for pos in [&mut after.anchor, &mut after.head] {
                if *pos >= start {
                    *pos += unit;
                }
            }
        }
        // `after` was shifted against original offsets line by line from the bottom, which is
        // the same as mapping through all insertions at once.
        self.edit(changes, after, EditKind::Other, now);
    }

    /// Shift-Tab, as `dedentListItem`: one unit (or one tab, or the shorter run of spaces) off
    /// every touched line.
    fn outdent(&mut self, now: u64) {
        self.pending_closers.clear();
        let sel = self.sel;
        let first = self.rope.char_to_line(sel.from());
        let last = self.rope.char_to_line(sel.to());
        let mut after = sel;
        let mut changes = Vec::new();
        for line in (first..=last).rev() {
            let text = self.line_text(line);
            let remove = if text.starts_with('\t') {
                1
            } else {
                text.chars().take_while(|&c| c == ' ').count().min(INDENT_UNIT.len())
            };
            if remove == 0 {
                continue;
            }
            let start = self.line_start(line);
            changes.push((start, remove, String::new()));
            for pos in [&mut after.anchor, &mut after.head] {
                if *pos >= start + remove {
                    *pos -= remove;
                } else if *pos > start {
                    *pos = start;
                }
            }
        }
        if !changes.is_empty() {
            self.edit(changes, after, EditKind::Other, now);
        }
    }

    /// What copy and cut put on the clipboard: the selection, or the caret's whole line.
    fn clipboard_text(&self) -> String {
        if let Some(text) = self.selected_text() {
            return text;
        }
        let line = self.rope.char_to_line(self.sel.head);
        format!("{}\n", self.line_text(line))
    }

    // --- motion ----------------------------------------------------------------------------

    /// A position inside a task box moves out of it, the way it was heading: in live preview
    /// the box is one step for the caret (`atomicRanges` on the desktop).
    fn skip_box(&self, pos: usize, forward: bool) -> usize {
        if self.mode != Mode::Live {
            return pos;
        }
        let line = self.rope.char_to_line(pos);
        let record = &self.lines[line];
        let may_hold_a_box = match record.kind {
            super::LineKind::Task { .. } => true,
            super::LineKind::Quote => record.depth > 0,
            _ => false,
        };
        if !may_hold_a_box {
            return pos;
        }
        let start = self.line_start(line);
        match inline::checkbox_range(&self.line_text(line)) {
            Some((from, to)) if pos > start + from && pos < start + to => {
                start + if forward { to } else { from }
            }
            _ => pos,
        }
    }

    /// One grapheme cluster forward or back; a line break is one step.
    pub(super) fn step(&self, pos: usize, forward: bool) -> usize {
        self.skip_box(self.step_grapheme(pos, forward), forward)
    }

    fn step_grapheme(&self, pos: usize, forward: bool) -> usize {
        let line = self.rope.char_to_line(pos);
        let start = self.line_start(line);
        let col = pos - start;
        let text = self.line_text(line);
        if forward {
            if col >= self.line_len(line) {
                return (pos + 1).min(self.rope.len_chars());
            }
            let mut at = 0;
            for grapheme in text.graphemes(true) {
                at += grapheme.chars().count();
                if at > col {
                    return start + at;
                }
            }
            start + at
        } else {
            if col == 0 {
                return pos.saturating_sub(1);
            }
            let mut at = 0;
            for grapheme in text.graphemes(true) {
                let next = at + grapheme.chars().count();
                if next >= col {
                    return start + at;
                }
                at = next;
            }
            start + at
        }
    }

    /// CodeMirror's `moveByGroup`: over whitespace, then over one run of the same category.
    pub(super) fn word_step(&self, pos: usize, forward: bool) -> usize {
        let line = self.rope.char_to_line(pos);
        let start = self.line_start(line);
        let chars: Vec<char> = self.line_text(line).chars().collect();
        let mut col = pos - start;
        if (forward && col >= chars.len()) || (!forward && col == 0) {
            return self.step(pos, forward);
        }
        let mut category = Category::Space;
        loop {
            let next = if forward { chars.get(col) } else { col.checked_sub(1).and_then(|i| chars.get(i)) };
            let Some(&c) = next else { break };
            let this = categorize(c);
            if category == Category::Space {
                category = this;
            } else if this != category {
                break;
            }
            if forward { col += 1 } else { col -= 1 }
        }
        self.skip_box(start + col, forward)
    }

    /// The run of same-category characters around `pos` (double click).
    fn word_around(&self, pos: usize) -> Selection {
        let line = self.rope.char_to_line(pos);
        let start = self.line_start(line);
        let chars: Vec<char> = self.line_text(line).chars().collect();
        if chars.is_empty() {
            return Selection::caret(pos);
        }
        let at = (pos - start).min(chars.len() - 1);
        let category = categorize(chars[at]);
        let from = (0..at).rev().take_while(|&i| categorize(chars[i]) == category).last().unwrap_or(at);
        let to = (at..chars.len()).take_while(|&i| categorize(chars[i]) == category).last().unwrap_or(at) + 1;
        Selection { anchor: start + from, head: start + to }
    }

    /// Home, as `cursorLineBoundaryBackward`: the start of the visual row, then the start of the
    /// line — where it first stops behind the indentation.
    fn line_boundary_backward(&mut self, head: usize) -> usize {
        let (at, _) = self.locate(head, self.stick_end);
        let line_from = self.line_start(at.line);
        let layout = self.layout(at.line);
        let mut target = line_from + if at.row == 0 { 0 } else { layout.rows[at.row].start as usize };
        if target == head {
            target = line_from;
        }
        if target == line_from {
            let indent = self.line_text(at.line).chars().take_while(|c| c.is_whitespace()).count();
            if indent > 0 && head != line_from + indent {
                target = line_from + indent;
            }
        }
        target
    }

    fn move_caret(&mut self, motion: Motion, extend: bool) {
        let sel = self.sel;
        let vertical = matches!(motion, Motion::Up | Motion::Down | Motion::PageUp | Motion::PageDown);
        let mut sticks = false;
        let head = match motion {
            // Without Shift, ← and → collapse a selection to its near end first.
            Motion::Left if !extend && !sel.is_empty() => sel.from(),
            Motion::Right if !extend && !sel.is_empty() => sel.to(),
            Motion::Left => self.step(sel.head, false),
            Motion::Right => self.step(sel.head, true),
            Motion::WordLeft => self.word_step(sel.head, false),
            Motion::WordRight => self.word_step(sel.head, true),
            Motion::DocStart => 0,
            Motion::DocEnd => self.rope.len_chars(),
            Motion::LineStart => self.line_boundary_backward(sel.head),
            Motion::LineEnd => {
                let (at, _) = self.locate(sel.head, self.stick_end);
                let (offset, at_wrap) = self.offset_in_row(at, usize::MAX);
                if offset == sel.head && at_wrap {
                    // Already at the end of the visual row: on to the end of the line, as
                    // `cursorLineBoundaryForward` does.
                    self.line_start(at.line) + self.line_len(at.line)
                } else {
                    sticks = at_wrap;
                    offset
                }
            }
            Motion::Up | Motion::Down | Motion::PageUp | Motion::PageDown => {
                let (at, col) = self.locate(sel.head, self.stick_end);
                let goal = *self.goal_col.get_or_insert(col);
                let page = i32::from(self.height.max(2)) - 1;
                let rows = match motion {
                    Motion::Up => -1,
                    Motion::Down => 1,
                    Motion::PageUp => -page,
                    _ => page,
                };
                let target = self.caret_row_offset(at, rows);
                if target == at {
                    // Already on the first or last row: go to the very start or end.
                    if rows < 0 { 0 } else { self.rope.len_chars() }
                } else {
                    if matches!(motion, Motion::PageUp | Motion::PageDown) {
                        self.scroll_by(rows);
                    }
                    let (offset, at_wrap) = self.offset_in_row(target, goal);
                    sticks = at_wrap;
                    offset
                }
            }
        };
        // E12: a fold is one step for ← and →.
        let head = if vertical { head } else { self.skip_folds(head, head > sel.head) };
        self.sel = if extend { Selection { anchor: sel.anchor, head } } else { Selection::caret(head) };
        self.stick_end = sticks;
        self.after_motion(vertical);
    }
}
