//! The formatting commands (E4, W8) and the code-fence helpers (E10), ported from
//! `shared/notesEngine/src/formattingCommands.ts`, `taskListShortcut.ts` and the fence functions
//! of `editorExtensions.ts`. `golden/expected/editor.json` holds what CodeMirror does with the
//! same documents and selections; the tests in `golden.rs` hold the port to it.

use super::history::EditKind;
use super::scan::LineKind;
use super::{Editor, Selection};
use crate::text::is_js_space;

/// The commands of `formattingCommands`, by the names the desktop gives them.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Format {
    Bold,
    Italic,
    Strike,
    Highlight,
    Code,
    Link,
    Wiki,
    Comment,
    Heading,
    Quote,
    Bullet,
    Ordered,
    Callout,
    Fence,
}

enum Shape {
    /// `wrapSelection(before, after)`.
    Wrap(&'static str, &'static str),
    /// `prefixLines(prefix)`.
    Prefix(&'static str),
}

impl Format {
    pub const ALL: [Format; 14] = [
        Format::Bold,
        Format::Italic,
        Format::Strike,
        Format::Highlight,
        Format::Code,
        Format::Link,
        Format::Wiki,
        Format::Comment,
        Format::Heading,
        Format::Quote,
        Format::Bullet,
        Format::Ordered,
        Format::Callout,
        Format::Fence,
    ];

    /// The key of `formattingCommands` this is.
    pub const fn name(self) -> &'static str {
        match self {
            Format::Bold => "bold",
            Format::Italic => "italic",
            Format::Strike => "strike",
            Format::Highlight => "highlight",
            Format::Code => "code",
            Format::Link => "link",
            Format::Wiki => "wiki",
            Format::Comment => "comment",
            Format::Heading => "heading",
            Format::Quote => "quote",
            Format::Bullet => "bullet",
            Format::Ordered => "ordered",
            Format::Callout => "callout",
            Format::Fence => "fence",
        }
    }

    const fn shape(self) -> Shape {
        match self {
            Format::Bold => Shape::Wrap("**", "**"),
            Format::Italic => Shape::Wrap("*", "*"),
            Format::Strike => Shape::Wrap("~~", "~~"),
            Format::Highlight => Shape::Wrap("==", "=="),
            Format::Code => Shape::Wrap("`", "`"),
            Format::Link => Shape::Wrap("[", "](https://)"),
            Format::Wiki => Shape::Wrap("[[", "]]"),
            Format::Comment => Shape::Wrap("%%", "%%"),
            Format::Heading => Shape::Prefix("## "),
            Format::Quote => Shape::Prefix("> "),
            Format::Bullet => Shape::Prefix("- "),
            Format::Ordered => Shape::Prefix("1. "),
            Format::Callout => Shape::Wrap("> [!info] Note\n> ", ""),
            Format::Fence => Shape::Wrap("```\n", "\n```"),
        }
    }
}

/// Replacements in the coordinates of the document before any of them: `(from, to, insert)`,
/// ascending and not overlapping — a CodeMirror `ChangeSet`.
#[derive(Default)]
pub(crate) struct Changes(pub Vec<(usize, usize, String)>);

impl Changes {
    pub fn push(&mut self, from: usize, to: usize, insert: impl Into<String>) {
        self.0.push((from, to, insert.into()));
    }

    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }

    /// `ChangeDesc.mapPos`: where `pos` is after the changes. `assoc` decides the side of an
    /// insertion at `pos` (negative: before it).
    pub fn map(&self, pos: usize, assoc: i8) -> usize {
        let mut delta = 0isize;
        for (from, to, insert) in &self.0 {
            if pos < *from {
                break;
            }
            let inserted = insert.chars().count() as isize;
            let removed = (to - from) as isize;
            if *to > pos || (*to == pos && assoc < 0 && removed == 0) {
                let start = *from as isize + delta;
                return (if pos == *from || assoc < 0 { start } else { start + inserted }) as usize;
            }
            delta += inserted - removed;
        }
        (pos as isize + delta) as usize
    }

    /// `SelectionRange.map`: a caret maps with `assoc`; a range keeps what it covered.
    pub fn map_selection(&self, sel: Selection, assoc: i8) -> Selection {
        if sel.is_empty() {
            return Selection::caret(self.map(sel.head, assoc));
        }
        let (from, to) = (self.map(sel.from(), 1), self.map(sel.to(), -1));
        if sel.anchor <= sel.head {
            Selection { anchor: from, head: to }
        } else {
            Selection { anchor: to, head: from }
        }
    }
}

impl Editor {
    /// Applies a change set as one undo step and sets the selection.
    pub(crate) fn change(&mut self, mut changes: Changes, after: Selection, now: u64) {
        self.pending_closers.clear();
        changes.0.sort_by_key(|change| change.0);
        // From the end of the document back, so every offset is still the original one when
        // its replacement is made.
        let sequential =
            changes.0.into_iter().rev().map(|(from, to, insert)| (from, to - from, insert)).collect();
        self.edit(sequential, after, EditKind::Other, now);
    }

    fn slice(&self, from: usize, to: usize) -> String {
        self.rope.slice(from..to.min(self.rope.len_chars())).to_string()
    }

    pub(crate) fn format(&mut self, format: Format, now: u64) {
        match format.shape() {
            Shape::Wrap(before, after) => self.wrap_selection(before, after, now),
            Shape::Prefix(prefix) => self.prefix_lines(prefix, now),
        }
    }

    /// `wrapSelection`: unwraps when the selection is already surrounded by the markers,
    /// otherwise wraps it — or the placeholder `text` when nothing is selected.
    fn wrap_selection(&mut self, before: &str, after: &str, now: u64) {
        let (from, to) = (self.sel.from(), self.sel.to());
        let (before_len, after_len) = (before.chars().count(), after.chars().count());
        let outside = from >= before_len
            && self.slice(from - before_len, from) == before
            && self.slice(to, to + after_len) == after;
        let mut changes = Changes::default();
        if outside {
            changes.push(from - before_len, from, "");
            if after_len > 0 {
                changes.push(to, to + after_len, "");
            }
            let selection = Selection { anchor: from - before_len, head: to - before_len };
            self.change(changes, selection, now);
            return;
        }
        let selected = self.slice(from, to);
        let text = if selected.is_empty() { "text" } else { selected.as_str() };
        changes.push(from, to, format!("{before}{text}{after}"));
        let anchor = from + before_len;
        self.change(changes, Selection { anchor, head: anchor + text.chars().count() }, now);
    }

    /// The first and last line a line command works on: a selection that ends at the start of a
    /// line does not include that line.
    fn selected_lines(&self) -> (usize, usize) {
        let (from, to) = (self.sel.from(), self.sel.to());
        let last = if to > from { to - 1 } else { to };
        (self.rope.char_to_line(from), self.rope.char_to_line(last.max(from)))
    }

    /// `prefixLines`: adds the prefix to every selected line, or removes it when all have it.
    fn prefix_lines(&mut self, prefix: &str, now: u64) {
        let (first, last) = self.selected_lines();
        let remove = (first..=last).all(|line| self.line_text(line).starts_with(prefix));
        let length = prefix.chars().count();
        let mut changes = Changes::default();
        for line in first..=last {
            let start = self.line_start(line);
            if remove {
                changes.push(start, start + length, "");
            } else {
                changes.push(start, start, prefix);
            }
        }
        let selection = changes.map_selection(self.sel, -1);
        self.change(changes, selection, now);
    }

    /// `toggleTaskListItem` (Mod-l): plain text and list items become tasks; when every selected
    /// line already is one, their boxes are checked — or unchecked when all are checked.
    pub(crate) fn toggle_task(&mut self, now: u64) {
        let (first, last) = self.selected_lines();
        let lines: Vec<(usize, String, TaskLine)> = (first..=last)
            .map(|line| {
                let text = self.line_text(line);
                let parsed = TaskLine::parse(&text);
                (self.line_start(line), text, parsed)
            })
            .collect();
        let all_tasks = lines.iter().all(|(_, _, parsed)| parsed.task.is_some());
        let all_checked =
            all_tasks && lines.iter().all(|(_, _, parsed)| matches!(parsed.task, Some('x' | 'X')));
        let mut changes = Changes::default();
        for (start, text, parsed) in &lines {
            let chars: Vec<char> = text.chars().collect();
            if parsed.task.is_some() {
                if !all_tasks {
                    continue;
                }
                let Some(bracket) = (parsed.indent + parsed.bullet..chars.len()).find(|&at| chars[at] == '[')
                else {
                    continue;
                };
                changes.push(start + bracket + 1, start + bracket + 2, if all_checked { " " } else { "x" });
            } else if parsed.bullet > 0 {
                let after_bullet = start + chars.len() - parsed.rest;
                changes.push(after_bullet, after_bullet, "[ ] ");
            } else {
                changes.push(start + parsed.indent, start + parsed.indent, "- [ ] ");
            }
        }
        if changes.is_empty() {
            return;
        }
        // A caret sitting exactly where the marker goes in lands after it.
        let selection = changes.map_selection(self.sel, 1);
        self.change(changes, selection, now);
    }

    /// Swaps `[ ]` and `[x]` at a task box (a click on it).
    pub(crate) fn flip_checkbox(&mut self, checked: bool, from: usize, to: usize, now: u64) {
        let mut changes = Changes::default();
        changes.push(from, to, if checked { "[ ]" } else { "[x]" });
        let selection = changes.map_selection(self.sel, -1);
        self.change(changes, selection, now);
    }

    /// `exitCodeBlock` (Esc, Mod-Enter): from inside a code block to the line after its closing
    /// fence, adding that line when the fence is the last one. Returns whether it applied.
    pub(crate) fn exit_code_block(&mut self, now: u64) -> bool {
        let line = self.rope.char_to_line(self.sel.head);
        if !matches!(self.lines[line].kind, LineKind::FenceOpen | LineKind::FenceBody | LineKind::FenceClose)
        {
            return false;
        }
        // The first line below that is ``` and nothing else.
        let is_closing = |text: &str| {
            text.strip_prefix("```").is_some_and(|rest| rest.chars().all(|c| matches!(c, ' ' | '\t')))
        };
        let Some(fence) = (line + 1..self.lines.len()).find(|&at| is_closing(&self.line_text(at))) else {
            return false;
        };
        let len = self.rope.len_chars();
        if fence + 1 < self.lines.len() {
            self.sel = Selection::caret(self.line_start(fence + 1));
            self.stick_end = false;
            self.after_motion(false);
        } else {
            let mut changes = Changes::default();
            changes.push(len, len, "\n");
            self.change(changes, Selection::caret(len + 1), now);
        }
        true
    }

    /// `maybeAutoCloseFence`: after a change that leaves the caret right behind a ``` that opens
    /// a code block, the closing fence is added on the next line.
    pub(crate) fn auto_close_fence(&mut self, now: u64) {
        if !self.sel.is_empty() {
            return;
        }
        let pos = self.sel.head;
        let line = self.rope.char_to_line(pos);
        if self.lines[line].kind != LineKind::FenceOpen {
            return;
        }
        let text = self.line_text(line);
        let col = pos - self.line_start(line);
        let before: String = text.chars().take(col).collect();
        let after: String = text.chars().skip(col).collect();
        if before.trim_start_matches(is_js_space) != "```" || !after.chars().all(is_js_space) {
            return;
        }
        if line + 1 < self.lines.len() && self.line_text(line + 1).trim_matches(is_js_space) == "```" {
            return;
        }
        let mut changes = Changes::default();
        changes.push(pos, pos, "\n```");
        self.change(changes, Selection::caret(pos), now);
    }
}

/// `LINE_RE` of `taskListShortcut.ts`, in chars: indent, list marker with its blanks, task box.
struct TaskLine {
    indent: usize,
    /// Chars of the list marker without the blanks after it; 0 when the line has none.
    bullet: usize,
    /// The character in the box, when the line is a task.
    task: Option<char>,
    /// Chars after the marker (and after the box, when there is one).
    rest: usize,
}

impl TaskLine {
    fn parse(text: &str) -> Self {
        let chars: Vec<char> = text.chars().collect();
        let len = chars.len();
        let blank = |c: &char| matches!(c, ' ' | '\t');
        let indent = chars.iter().take_while(|c| is_js_space(**c)).count();
        let mut at = indent;
        // `([-*+]|\d+[.)])[ \t]+`
        let marker = match chars.get(at) {
            Some('-' | '*' | '+') => 1,
            Some(c) if c.is_ascii_digit() => {
                let digits = chars[at..].iter().take_while(|c| c.is_ascii_digit()).count();
                if matches!(chars.get(at + digits), Some('.' | ')')) { digits + 1 } else { 0 }
            }
            _ => 0,
        };
        let gap = chars[(at + marker).min(len)..].iter().take_while(|c| blank(c)).count();
        let bullet = if marker > 0 && gap > 0 { marker } else { 0 };
        if bullet > 0 {
            at += marker + gap;
        }
        // `\[([ xX])\][ \t]?`
        let boxed = at + 2 < len
            && chars[at] == '['
            && matches!(chars[at + 1], ' ' | 'x' | 'X')
            && chars[at + 2] == ']';
        let mut task = None;
        if boxed {
            task = Some(chars[at + 1]);
            at += 3;
            if chars.get(at).is_some_and(blank) {
                at += 1;
            }
        }
        // A box only counts on a list item (`[ ] foo` without a bullet is plain text).
        Self { indent, bullet, task: task.filter(|_| bullet > 0), rest: len - at }
    }
}
