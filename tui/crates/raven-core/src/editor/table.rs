//! Tables edited in place (E14) — what `shared/ui/src/lib/editor/editableTables.ts` does on the
//! desktop. In live preview and while reading, the lines of a markdown table are drawn as a
//! grid; the cell holding the caret shows its source and is edited where it stands. Tab,
//! Shift-Tab, Enter and the arrow keys walk the cells, Tab or Enter past the end add a row, Esc
//! leaves the table, and the row and column operations are a menu on the cell. A structural
//! edit writes the table back through [`serialize_table`], so the note keeps the GFM the
//! desktop writes.
//!
//! The source stays the only state: a cell is a char range of its line, the caret is an
//! ordinary offset inside one, and typing is an ordinary insertion there. A selection that
//! leaves its cell shows the whole table as source, as any other block shows its source to a
//! selection.

use std::rc::Rc;

use unicode_width::UnicodeWidthStr;

use super::history::EditKind;
use super::inline::{self, Face};
use super::layout::{
    CellSpec, Form, Layout, LineInfo, LinkDecor, TABLE_BODY, TABLE_HEADER, TABLE_SEPARATOR, TableMark,
};
use super::scan::{HAS_PIPE, IS_SEPARATOR, LineKind};
use super::{Action, Editor, Mode, Motion, Selection};
use crate::tables::{self, Align, MarkdownTable, serialize_table};
use crate::text::is_js_space;

/// The lines of one table: its header, the separator under it, and the body down to `last`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct TableBlock {
    pub first: usize,
    pub last: usize,
}

impl TableBlock {
    /// Rows of the table, the header included.
    fn rows(self) -> usize {
        self.last - self.first
    }
    /// The line of table row `row` (0 is the header).
    fn line_of(self, row: usize) -> usize {
        if row == 0 { self.first } else { self.first + row + 1 }
    }
    fn row_of(self, line: usize) -> usize {
        if line == self.first { 0 } else { line - self.first - 1 }
    }
}

/// A cell of a line, in chars of the line: its trimmed text, and how far the caret may go
/// behind it (a blank typed at its end, short of the blank before the next `|`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct CellSpan {
    pub start: u32,
    pub end: u32,
    pub limit: u32,
}

/// The column widths of a table: its first line, the cell being edited (line, column, the char
/// its source is shown up to), the widths.
pub(crate) type Grid = (usize, Option<(usize, usize, u32)>, Rc<[u16]>);

/// The cell the selection sits in.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct CellAt {
    pub line: usize,
    pub index: usize,
    pub span: CellSpan,
}

/// Where the caret goes in a cell it arrives in.
#[derive(Clone, Copy)]
enum Arrive {
    Start,
    End,
    /// At a cell column, on the cell's first row or its last.
    Col(usize, bool),
}

/// An entry of the menu on a cell: its text and whether it can be chosen.
pub type TableMenuItem = (&'static str, bool);

/// The menu on a cell (right click): the cell it is for and the 13 operations of the desktop.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TableMenu {
    /// The table's first line, and the cell's row (0 is the header) and column.
    pub at: (usize, usize, usize),
    pub items: Vec<TableMenuItem>,
}

pub const TABLE_MENU: [&str; 13] = [
    "insert row above",
    "insert row below",
    "delete row",
    "move row up",
    "move row down",
    "insert column left",
    "insert column right",
    "delete column",
    "move column left",
    "move column right",
    "align left",
    "align center",
    "align right",
];

/// The cells of a line as char ranges.
pub(crate) fn cell_spans(text: &str) -> Vec<CellSpan> {
    let ranges = tables::cell_ranges(text);
    let ascii = text.is_ascii();
    let chars = |byte: usize| if ascii { byte as u32 } else { text[..byte].chars().count() as u32 };
    let mut spans = Vec::with_capacity(ranges.len());
    for (index, range) in ranges.iter().enumerate() {
        let gap_end = ranges.get(index + 1).map_or(text.len(), |next| next.start);
        let gap = &text[range.end.min(gap_end)..gap_end];
        let limit = match gap.find('|') {
            Some(pipe) => {
                let blank = gap[..pipe].chars().next_back().filter(|c| is_js_space(*c));
                range.end + pipe - blank.map_or(0, char::len_utf8)
            }
            None => text.len(),
        };
        spans.push(CellSpan { start: chars(range.start), end: chars(range.end), limit: chars(limit) });
    }
    spans
}

/// The parts of a cell's text a rendered `<br>` separates: where each starts, in chars.
fn break_parts(text: &str) -> Vec<(u32, &str)> {
    let mut parts = Vec::new();
    let (mut from, mut from_chars, mut at_chars) = (0, 0u32, 0u32);
    let bytes = text.as_bytes();
    let mut at = 0;
    while at < bytes.len() {
        if bytes[at] == b'<' && bytes.len() - at >= 4 && bytes[at + 1..at + 3].eq_ignore_ascii_case(b"br") {
            // `/<br\s*\/?>/i`
            let mut end = at + 3;
            while end < bytes.len() && bytes[end].is_ascii_whitespace() {
                end += 1;
            }
            if bytes.get(end) == Some(&b'/') {
                end += 1;
            }
            if bytes.get(end) == Some(&b'>') {
                parts.push((from_chars, &text[from..at]));
                at_chars += (end + 1 - at) as u32;
                at = end + 1;
                (from, from_chars) = (at, at_chars);
                continue;
            }
        }
        let len = text[at..].chars().next().map_or(1, char::len_utf8);
        at += len;
        at_chars += 1;
    }
    parts.push((from_chars, &text[from..]));
    parts
}

/// Shrinks the widest columns until the grid fits `room` cells (a column keeps 3 at least).
fn fit_columns(widths: &mut [u16], room: usize) {
    const LEAST: u16 = 3;
    let total = |widths: &[u16]| 1 + widths.iter().map(|w| usize::from(*w) + 3).sum::<usize>();
    while total(widths) > room {
        let Some(widest) = widths.iter().copied().max().filter(|w| *w > LEAST) else { return };
        let below = widths.iter().copied().filter(|w| *w < widest).max().unwrap_or(LEAST).max(LEAST);
        let count = widths.iter().filter(|w| **w == widest).count();
        let over = total(widths) - room;
        let cut = (usize::from(widest - below)).min(over.div_ceil(count)) as u16;
        for width in widths.iter_mut().filter(|w| **w == widest) {
            *width -= cut;
        }
    }
}

impl Editor {
    // --- which lines are tables --------------------------------------------------------------

    /// `findMarkdownTables` over the scanner's records: a line holding a `|` with a separator
    /// line under it, and the lines holding a `|` that follow.
    pub(super) fn table_blocks(&mut self) -> Rc<Vec<TableBlock>> {
        if let Some((revision, blocks)) = &self.tables
            && *revision == self.revision
        {
            return Rc::clone(blocks);
        }
        let mut blocks = Vec::new();
        let mut line = 0;
        let count = self.lines.len();
        while line + 1 < count {
            if self.lines[line].table & HAS_PIPE != 0 && self.lines[line + 1].table & IS_SEPARATOR != 0 {
                let mut last = line + 1;
                while last + 1 < count && self.lines[last + 1].table & HAS_PIPE != 0 {
                    last += 1;
                }
                blocks.push(TableBlock { first: line, last });
                line = last + 1;
            } else {
                line += 1;
            }
        }
        let blocks = Rc::new(blocks);
        self.tables = Some((self.revision, Rc::clone(&blocks)));
        blocks
    }

    /// The table `line` belongs to, whatever it is shown as.
    pub(crate) fn table_of(&mut self, line: usize) -> Option<TableBlock> {
        if self.lines[line].table == 0 {
            return None;
        }
        let blocks = self.table_blocks();
        let at = blocks.partition_point(|block| block.last < line);
        blocks.get(at).copied().filter(|block| block.first <= line)
    }

    /// The cell of a table's line holding the selection: both ends in one cell (a caret always
    /// is in the nearest). `None` on the separator line and for a selection across cells.
    pub(crate) fn selection_cell(&mut self) -> Option<CellAt> {
        let (from, to) = (self.sel.from(), self.sel.to());
        let line = self.rope.char_to_line(from);
        if self.rope.char_to_line(to) != line {
            return None;
        }
        let block = self.table_of(line)?;
        if line == block.first + 1 {
            return None;
        }
        let start = self.line_start(line);
        let (from, to) = ((from - start) as u32, (to - start) as u32);
        let spans = cell_spans(&self.line_text(line));
        let index = spans.iter().rposition(|span| span.start <= from).unwrap_or(0);
        let span = *spans.get(index)?;
        (from == to || (span.start <= from && to <= span.limit)).then_some(CellAt { line, index, span })
    }

    /// The table `line` is drawn as a grid of right now.
    pub(crate) fn grid_of(&mut self, line: usize) -> Option<TableBlock> {
        if self.mode == Mode::Source {
            return None;
        }
        let block = self.table_of(line)?;
        if self.mode == Mode::Live {
            let ((first, last), cell) = self.reveal_state();
            if cell.is_none() && (first..=last).contains(&line) {
                return None;
            }
        }
        Some(block)
    }

    /// The cell being edited: the selection's, in live preview.
    pub(crate) fn editing_cell(&mut self) -> Option<(CellAt, TableBlock)> {
        if self.mode != Mode::Live {
            return None;
        }
        let cell = self.reveal_state().1?;
        Some((cell, self.table_of(cell.line)?))
    }

    /// How far the cell being edited reaches: its text, and the blanks typed behind it up to
    /// the caret.
    fn cell_edge(&self, cell: CellAt) -> u32 {
        let to = (self.sel.to() - self.line_start(cell.line)) as u32;
        cell.span.end.max(to.min(cell.span.limit))
    }

    // --- layout ------------------------------------------------------------------------------

    fn cell_layout(&self, text: &str, form: Form, width: usize, header: bool) -> Layout {
        let (mut spans, links) = inline::spans_and_links(text, LineKind::Paragraph, 0, false);
        if header {
            for span in &mut spans {
                span.face = span.face.with(Face::BOLD);
            }
        }
        let decor: Vec<LinkDecor> = match (&self.links, form) {
            (Some(context), Form::Rendered) => links.iter().map(|link| context.decor(link)).collect(),
            _ => Vec::new(),
        };
        let info = LineInfo {
            kind: LineKind::Paragraph,
            spans: &spans,
            prefix: 0,
            lang: None,
            links: &decor,
            embed_rows: 0,
            scale: 1,
        };
        Layout::build(text, &info, form, width)
    }

    /// The cells of a line and the width each takes rendered, unwrapped.
    fn natural_widths(&mut self, line: usize) -> Rc<[u16]> {
        if let Some(widths) = &self.cell_widths[line] {
            return Rc::clone(widths);
        }
        let text = self.line_text(line);
        let chars: Vec<char> = text.chars().collect();
        let widths: Rc<[u16]> = cell_spans(&text)
            .iter()
            .map(|span| {
                let cell: String = chars[span.start as usize..span.end as usize].iter().collect();
                break_parts(&cell)
                    .iter()
                    .map(|(_, part)| {
                        self.cell_layout(part, Form::Rendered, usize::from(u16::MAX), false).row_width(0)
                    })
                    .max()
                    .unwrap_or(0)
                    .min(usize::from(u16::MAX)) as u16
            })
            .collect();
        self.cell_widths[line] = Some(Rc::clone(&widths));
        widths
    }

    fn table_align(&self, block: TableBlock) -> Vec<Align> {
        tables::separator_row(&self.line_text(block.first + 1)).unwrap_or_default()
    }

    /// The width of every column: its widest cell, the cell being edited at its source width,
    /// cut down together until the grid fits the text area.
    fn column_widths(&mut self, block: TableBlock, focus: Option<(usize, usize, u32)>) -> Rc<[u16]> {
        let key = (self.revision, self.width);
        if self.grids.0 != key {
            self.grids = (key, Vec::new());
        }
        if let Some((_, _, widths)) =
            self.grids.1.iter().find(|entry| entry.0 == block.first && entry.1 == focus)
        {
            return Rc::clone(widths);
        }
        let mut widths = vec![3u16; self.table_align(block).len()];
        for line in (block.first..=block.last).filter(|line| *line != block.first + 1) {
            let natural = self.natural_widths(line);
            if natural.len() > widths.len() {
                widths.resize(natural.len(), 3);
            }
            for (width, cell) in widths.iter_mut().zip(natural.iter()) {
                *width = (*width).max(*cell);
            }
        }
        if let Some((line, index, edge)) = focus {
            let text = self.line_text(line);
            let spans = cell_spans(&text);
            if let (Some(span), Some(width)) = (spans.get(index), widths.get_mut(index)) {
                let source: String =
                    text.chars().skip(span.start as usize).take((edge - span.start) as usize).collect();
                // The caret behind the text stands in the blank before the border.
                *width = (*width).max(source.width().min(usize::from(u16::MAX)) as u16);
            }
        }
        fit_columns(&mut widths, self.wrap_width());
        let widths: Rc<[u16]> = widths.into();
        self.grids.1.push((block.first, focus, Rc::clone(&widths)));
        widths
    }

    /// The layout of a line of a table drawn as a grid; `None` when the line is not one.
    pub(crate) fn table_layout(&mut self, line: usize) -> Option<Rc<Layout>> {
        let block = self.grid_of(line)?;
        let editing = self.editing_cell().filter(|(_, at)| *at == block).map(|(cell, _)| cell);
        let table_focus = editing.map(|cell| (cell.line, cell.index, self.cell_edge(cell)));
        let widths = self.column_widths(block, table_focus);
        let role = match line - block.first {
            0 => TABLE_HEADER,
            1 => TABLE_SEPARATOR,
            _ => TABLE_BODY,
        };
        let focus = table_focus.filter(|focus| focus.0 == line).map(|(_, index, edge)| (index, edge));
        let mark = TableMark { widths: Rc::clone(&widths), focus, role: (role, line == block.last) };
        if let Some(layout) = &self.layouts[line]
            && layout.table.as_ref() == Some(&mark)
        {
            return Some(Rc::clone(layout));
        }
        let text = self.line_text(line);
        let chars: Vec<char> = text.chars().collect();
        let len = chars.len() as u32;
        let mut cells = Vec::new();
        if role != TABLE_SEPARATOR {
            let align = self.table_align(block);
            let spans = cell_spans(&text);
            for (index, width) in widths.iter().enumerate() {
                let align = match align.get(index) {
                    Some(Align::Center) => 1,
                    Some(Align::Right) => 2,
                    _ => 0,
                };
                // A row shorter than the table has empty cells at its end.
                let Some(span) = spans.get(index) else {
                    cells.push(CellSpec { start: len, end: len, parts: Vec::new(), align });
                    continue;
                };
                let width = usize::from(*width);
                let (end, parts) = match focus {
                    Some((focused, edge)) if focused == index => {
                        let source: String = chars[span.start as usize..edge as usize].iter().collect();
                        (edge, vec![(0, self.cell_layout(&source, Form::Revealed, width, false))])
                    }
                    _ => {
                        let cell: String = chars[span.start as usize..span.end as usize].iter().collect();
                        let parts = break_parts(&cell)
                            .into_iter()
                            .map(|(at, part)| {
                                (at, self.cell_layout(part, Form::Rendered, width, role == TABLE_HEADER))
                            })
                            .collect();
                        (span.end, parts)
                    }
                };
                cells.push(CellSpec { start: span.start, end, parts, align });
            }
        }
        let layout = Rc::new(Layout::table_line(Form::Rendered, len, mark, cells));
        self.layouts[line] = Some(Rc::clone(&layout));
        Some(layout)
    }

    // --- the table as a value ----------------------------------------------------------------

    fn block_range(&self, block: TableBlock) -> (usize, usize) {
        (self.line_start(block.first), self.line_start(block.last) + self.line_len(block.last))
    }

    /// The table with every row as wide as the widest, the cell being edited as it stands
    /// (`current()` of the desktop widget).
    fn table_model(&mut self, block: TableBlock) -> Option<MarkdownTable> {
        let (from, to) = self.block_range(block);
        let text = self.rope.slice(from..to).to_string();
        let mut found = tables::find_markdown_tables(&text);
        if found.len() != 1 || found[0].from != 0 || found[0].to != text.len() {
            return None;
        }
        let mut table = found.remove(0).squared();
        if let Some((cell, at)) = self.editing_cell()
            && at == block
        {
            let edge = self.cell_edge(cell);
            let source: String = self
                .line_text(cell.line)
                .chars()
                .skip(cell.span.start as usize)
                .take((edge - cell.span.start) as usize)
                .collect();
            if let Some(slot) =
                table.rows.get_mut(block.row_of(cell.line)).and_then(|row| row.get_mut(cell.index))
            {
                *slot = source;
            }
        }
        Some(table)
    }

    /// Writes `table` over the block when its text differs (`commit`): one undo step that
    /// replaces only what changed. The selection is left for the caller to place.
    fn table_commit(&mut self, block: TableBlock, table: &MarkdownTable, now: u64) -> bool {
        let (from, to) = self.block_range(block);
        let old: Vec<char> = self.rope.slice(from..to).chars().collect();
        let new: Vec<char> = serialize_table(table).chars().collect();
        if old == new {
            return false;
        }
        let head = old.iter().zip(&new).take_while(|(a, b)| a == b).count();
        let room = old.len().min(new.len()) - head;
        let tail = old.iter().rev().zip(new.iter().rev()).take(room).take_while(|(a, b)| a == b).count();
        let insert: String = new[head..new.len() - tail].iter().collect();
        let sel = self.sel;
        self.edit(vec![(from + head, old.len() - head - tail, insert)], sel, EditKind::Other, now);
        true
    }

    /// Puts the caret in a cell of the table that starts on line `first`.
    fn focus_cell(&mut self, first: usize, row: usize, column: usize, arrive: Arrive) {
        let Some(block) = self.table_of(first) else { return };
        let line = block.line_of(row.min(block.rows() - 1));
        let spans = cell_spans(&self.line_text(line));
        let Some(index) = spans.len().checked_sub(1).map(|last| column.min(last)) else { return };
        let (start, span) = (self.line_start(line), spans[index]);
        self.sel = Selection::caret(start + span.end as usize);
        self.stick_end = false;
        let at = match arrive {
            Arrive::End => span.end,
            Arrive::Start => span.start,
            Arrive::Col(col, on_first) => {
                // With the caret in the cell, its layout is the source the caret moves in.
                let layout = self.layout(line);
                let (first_row, last_row) = layout.cell_rows(index);
                layout.cell_hit(if on_first { first_row } else { last_row }, index, col)
            }
        };
        self.sel = Selection::caret(start + at as usize);
    }

    /// `go`: write the table if it is not as the desktop writes it, add a row when `row` is
    /// past the last, and put the caret in the cell.
    fn table_go(&mut self, block: TableBlock, row: usize, column: usize, arrive: Arrive, now: u64) {
        if let Some(mut table) = self.table_model(block) {
            if row >= table.rows.len() {
                table.rows.push(vec![String::new(); table.width()]);
            }
            self.table_commit(block, &table, now);
        }
        self.focus_cell(block.first, row, column, arrive);
    }

    /// `leave`: the caret goes after the table (a line is added when the note ends with it),
    /// or to the end of the line before it (a line is added when the note starts with it).
    fn table_leave(&mut self, block: TableBlock, forward: bool, now: u64) {
        let (from, to) = self.block_range(block);
        if forward {
            if to == self.rope.len_chars() {
                self.edit(vec![(to, 0, "\n".to_owned())], Selection::caret(to + 1), EditKind::Other, now);
            } else {
                self.sel = Selection::caret(to + 1);
            }
        } else if from == 0 {
            self.edit(vec![(0, 0, "\n".to_owned())], Selection::caret(0), EditKind::Other, now);
        } else {
            self.sel = Selection::caret(from - 1);
        }
        self.stick_end = false;
    }

    /// Before the cell is edited: the table is written as the desktop writes it, the caret
    /// kept in its place in the cell.
    fn table_normalise(&mut self, cell: CellAt, block: TableBlock, now: u64) {
        let Some(table) = self.table_model(block) else { return };
        let start = self.line_start(cell.line);
        let relative = |at: usize| (at - start).saturating_sub(cell.span.start as usize);
        let (anchor, head) = (relative(self.sel.anchor), relative(self.sel.head));
        if !self.table_commit(block, &table, now) {
            return;
        }
        let start = self.line_start(cell.line);
        if let Some(span) = cell_spans(&self.line_text(cell.line)).get(cell.index) {
            let place = |at: usize| start + (span.start as usize + at).min(span.limit as usize);
            self.sel = Selection { anchor: place(anchor), head: place(head) };
        }
    }

    // --- keys --------------------------------------------------------------------------------

    /// What an action does while a cell is being edited; `false` leaves it to the editor.
    pub(crate) fn table_action(&mut self, action: &Action, now: u64) -> bool {
        if let Action::Click { x, y, count: 1, extend: false } = action {
            return self.table_click(*x, i32::from(*y), now);
        }
        let Some((cell, block)) = self.editing_cell() else { return false };
        if self.grid_of(cell.line).is_none() {
            return false;
        }
        let start = self.line_start(cell.line);
        let (lo, hi) = (start + cell.span.start as usize, start + self.cell_edge(cell) as usize);
        let (row, column) = (block.row_of(cell.line), cell.index);
        let width = cell_spans(&self.line_text(block.first)).len().max(self.table_align(block).len());
        let in_cell = lo <= self.sel.from() && self.sel.to() <= hi;
        match action {
            Action::Move(motion, extend) => {
                return self.table_move(*motion, *extend, cell, block, (lo, hi), now);
            }
            Action::Indent => {
                self.pending_closers.clear();
                let next = row * width + column + 1;
                self.table_go(block, next / width, next % width, Arrive::End, now);
            }
            Action::Outdent => {
                self.pending_closers.clear();
                match (row * width + column).checked_sub(1) {
                    Some(previous) => {
                        self.table_go(block, previous / width, previous % width, Arrive::End, now)
                    }
                    None => self.table_leave(block, false, now),
                }
            }
            Action::Newline => {
                self.pending_closers.clear();
                self.table_go(block, row + 1, column, Arrive::End, now);
            }
            Action::ExitCodeBlock => {
                self.pending_closers.clear();
                self.table_leave(block, true, now);
            }
            Action::SelectAll => {
                self.sel = Selection { anchor: lo, head: hi };
            }
            Action::ToggleTask => {}
            Action::Format(format) => {
                use super::Format::{Bold, Code, Comment, Highlight, Italic, Link, Strike, Wiki};
                if !matches!(format, Bold | Italic | Strike | Highlight | Code | Link | Wiki | Comment) {
                    return true;
                }
                self.table_normalise(cell, block, now);
                return false;
            }
            Action::Insert(_) | Action::Paste(_) | Action::SoftBreak if !in_cell => {
                // The caret stands outside any cell's text (it was put there, not moved there).
                return true;
            }
            Action::Insert(c) => {
                self.table_normalise(cell, block, now);
                if *c != '|' {
                    return false;
                }
                // `escapePipes`: a `|` in a cell is written `\|`.
                let escaped = self.sel.from().checked_sub(1).and_then(|at| self.char_at(at)) == Some('\\');
                self.pending_closers.clear();
                self.replace_selection(if escaped { "|" } else { "\\|" }, EditKind::Type, now);
            }
            Action::Paste(text) => {
                self.table_normalise(cell, block, now);
                self.pending_closers.clear();
                let text = tables::escape_pipes(&text.replace("\r\n", "\n").replace(['\n', '\r'], "<br>"));
                if !text.is_empty() {
                    self.replace_selection(&text, EditKind::Other, now);
                }
            }
            Action::SoftBreak => {
                self.table_normalise(cell, block, now);
                self.pending_closers.clear();
                self.replace_selection("<br>", EditKind::Other, now);
            }
            Action::Backspace | Action::BackspaceWord if self.sel.is_empty() && self.sel.head <= lo => {}
            Action::Delete | Action::DeleteWord if self.sel.is_empty() && self.sel.head >= hi => {}
            Action::Backspace | Action::BackspaceWord | Action::Delete | Action::DeleteWord | Action::Cut => {
                if self.sel.is_empty() && matches!(action, Action::Cut) {
                    return true;
                }
                self.table_normalise(cell, block, now);
                if !self.sel.is_empty() {
                    return false;
                }
                // Within the cell, whatever a word is.
                let Some((cell, _)) = self.editing_cell() else { return true };
                let start = self.line_start(cell.line);
                let (lo, hi) = (start + cell.span.start as usize, start + self.cell_edge(cell) as usize);
                let head = self.sel.head;
                let (from, to, kind) = match action {
                    Action::Backspace => return false,
                    Action::Delete => (head, self.step(head, true).min(hi), EditKind::DeleteForward),
                    Action::BackspaceWord => (self.word_step(head, false).max(lo), head, EditKind::Other),
                    _ => (head, self.word_step(head, true).min(hi), EditKind::Other),
                };
                self.pending_closers.clear();
                self.delete_range(from, to, kind, now);
            }
            _ => return false,
        }
        true
    }

    fn table_move(
        &mut self,
        motion: Motion,
        extend: bool,
        cell: CellAt,
        block: TableBlock,
        (lo, hi): (usize, usize),
        now: u64,
    ) -> bool {
        let sel = self.sel;
        let (row, column) = (block.row_of(cell.line), cell.index);
        let width = cell_spans(&self.line_text(block.first)).len().max(self.table_align(block).len());
        let last_row = cell.line == block.last;
        let vertical = matches!(motion, Motion::Up | Motion::Down);
        let start = self.line_start(cell.line);
        // Where the caret goes inside the cell, or `None` when it leaves it.
        let within = match motion {
            Motion::PageUp | Motion::PageDown => return false,
            Motion::Left if !extend && !sel.is_empty() => Some(sel.from()),
            Motion::Right if !extend && !sel.is_empty() => Some(sel.to()),
            Motion::Left => (sel.head > lo).then(|| self.step(sel.head, false).max(lo)),
            Motion::Right => (sel.head < hi).then(|| self.step(sel.head, true).min(hi)),
            Motion::WordLeft => Some(self.word_step(sel.head, false).clamp(lo, hi)),
            Motion::WordRight => Some(self.word_step(sel.head, true).clamp(lo, hi)),
            Motion::LineStart | Motion::DocStart => Some(lo),
            Motion::LineEnd | Motion::DocEnd => Some(hi),
            Motion::Up | Motion::Down => {
                let layout = self.layout(cell.line);
                let at = (sel.head.clamp(lo, hi) - start) as u32;
                let on = layout.row_of(at, false);
                let goal = *self.goal_col.get_or_insert(layout.col_of(on, at));
                let (first, last) = layout.cell_rows(column);
                match motion {
                    Motion::Up if on > first => Some(start + layout.cell_hit(on - 1, column, goal) as usize),
                    Motion::Down if on < last => Some(start + layout.cell_hit(on + 1, column, goal) as usize),
                    _ => None,
                }
            }
        };
        let goal = self.goal_col;
        match within {
            Some(head) => {
                let head = head.clamp(lo, hi);
                self.sel =
                    if extend { Selection { anchor: sel.anchor, head } } else { Selection::caret(head) };
            }
            // A selection stays in its cell.
            None if extend => {
                let head = if matches!(motion, Motion::Up | Motion::Left) { lo } else { hi };
                self.sel = Selection { anchor: sel.anchor, head };
            }
            None => match motion {
                Motion::Up if row > 0 => {
                    self.table_go(block, row - 1, column, Arrive::Col(goal.unwrap_or(0), false), now);
                }
                Motion::Down if !last_row => {
                    self.table_go(block, row + 1, column, Arrive::Col(goal.unwrap_or(0), true), now);
                }
                Motion::Left if column > 0 => self.table_go(block, row, column - 1, Arrive::End, now),
                Motion::Left if row > 0 => {
                    self.table_go(block, row - 1, width.saturating_sub(1), Arrive::End, now)
                }
                Motion::Right if column + 1 < width => {
                    self.table_go(block, row, column + 1, Arrive::Start, now)
                }
                Motion::Right if !last_row => self.table_go(block, row + 1, 0, Arrive::Start, now),
                Motion::Up | Motion::Left => self.table_leave(block, false, now),
                _ => self.table_leave(block, true, now),
            },
        }
        self.stick_end = false;
        self.after_motion(vertical);
        if vertical {
            self.goal_col = goal;
        }
        true
    }

    /// A caret that a motion left on a table's line but in none of its cells goes into the
    /// nearest one in the direction it was moving (`enter` of the desktop extension).
    pub(crate) fn snap_into_cell(&mut self, forward: bool) {
        if self.mode != Mode::Live || !self.sel.is_empty() {
            return;
        }
        let line = self.rope.char_to_line(self.sel.head);
        let Some(block) = self.table_of(line) else { return };
        let start = self.line_start(line);
        if line == block.first + 1 {
            // The separator line holds no cell.
            if forward && block.last > line {
                self.focus_cell(block.first, 1, 0, Arrive::Start);
            } else {
                self.focus_cell(block.first, 0, usize::MAX, Arrive::End);
            }
            return;
        }
        let at = (self.sel.head - start) as u32;
        let spans = cell_spans(&self.line_text(line));
        if spans.is_empty() || spans.iter().any(|span| span.start <= at && at <= span.limit) {
            return;
        }
        let target = if forward {
            spans.iter().find(|span| span.start >= at).map_or(spans[spans.len() - 1].end, |span| span.start)
        } else {
            spans.iter().rev().find(|span| span.limit <= at).map_or(spans[0].start, |span| span.end)
        };
        self.sel = Selection::caret(start + target as usize);
        self.stick_end = false;
    }

    /// A selection made by a double or triple click, or dragged from inside a cell, stays in
    /// the cell it started in.
    pub(crate) fn keep_in_cell(&mut self, anchor: usize) {
        if self.mode != Mode::Live {
            return;
        }
        let line = self.rope.char_to_line(anchor.min(self.rope.len_chars()));
        let Some(block) = self.table_of(line) else { return };
        if line == block.first + 1 {
            return;
        }
        let start = self.line_start(line);
        let at = (anchor - start) as u32;
        let spans = cell_spans(&self.line_text(line));
        let Some(span) = spans.iter().rev().find(|span| span.start <= at).or(spans.first()) else { return };
        let (lo, hi) = (start + span.start as usize, start + span.limit.max(span.end) as usize);
        let hi = if self.sel.to() <= hi { hi } else { start + span.end as usize };
        self.sel = Selection { anchor: self.sel.anchor.clamp(lo, hi), head: self.sel.head.clamp(lo, hi) };
    }

    // --- the mouse ---------------------------------------------------------------------------

    /// A plain click that a table answers itself: under a note's last table (the caret goes on
    /// a line after it), and on a border of the grid (the cell beside it).
    fn table_click(&mut self, x: u16, y: i32, now: u64) -> bool {
        if self.mode != Mode::Live {
            return false;
        }
        let hit = self.hit_at_cell(x, y);
        let last = self.lines.len() - 1;
        if hit.below {
            let Some(block) = self.grid_of(last) else { return false };
            self.table_leave(block, true, now);
            self.after_motion(false);
            return true;
        }
        let at = hit.at;
        let Some(block) = self.grid_of(at.line) else { return false };
        let layout = self.layout(at.line);
        if !layout.rows[at.row].virt {
            return false;
        }
        if at.line == last && layout.is_bottom_border(at.row) {
            // The bottom border of a note's last table is already under it.
            self.table_leave(block, true, now);
            self.after_motion(false);
            return true;
        }
        // The nearest row of cells: below the top border and the header's rule, above the
        // bottom border.
        let below = self.row_after(at).filter(|next| at.row == 0 && self.grid_of(next.line).is_some());
        let target = match below {
            Some(next) if !self.layout(next.line).rows[next.row].virt => Some(next),
            _ => self.row_before(at).filter(|previous| self.grid_of(previous.line).is_some()),
        };
        let Some(target) = target.filter(|row| !self.layout(row.line).rows[row.row].virt) else {
            return false;
        };
        let (offset, _) = self.offset_in_row(target, usize::from(x));
        self.sel = Selection::caret(offset);
        self.stick_end = false;
        self.after_motion(false);
        true
    }

    /// The cell being edited, as the desktop's `data-cell`: its row (0 is the header) and column.
    pub fn table_cell(&mut self) -> Option<(usize, usize)> {
        let (cell, block) = self.editing_cell()?;
        Some((block.row_of(cell.line), cell.index))
    }

    /// The menu on the cell under a cell of the viewport (right click), if a table's cell is
    /// there. The caret goes into the cell, as the desktop focuses it.
    pub fn table_menu_at(&mut self, x: u16, y: u16) -> Option<TableMenu> {
        if self.mode != Mode::Live {
            return None;
        }
        let hit = self.hit_at_cell(x, i32::from(y));
        if hit.below {
            return None;
        }
        let line = hit.at.line;
        let block = self.grid_of(line)?;
        if line == block.first + 1 || self.layout(line).rows[hit.at.row].virt {
            return None;
        }
        let start = self.line_start(line);
        let at = (hit.offset - start) as u32;
        let spans = cell_spans(&self.line_text(line));
        let column = spans.iter().rposition(|span| span.start <= at).unwrap_or(0);
        let row = block.row_of(line);
        if self.editing_cell().is_none_or(|(cell, _)| (cell.line, cell.index) != (line, column)) {
            self.focus_cell(block.first, row, column, Arrive::End);
            self.after_motion(false);
        }
        let table = self.table_model(block)?;
        let (rows, width) = (table.rows.len(), table.width());
        let align = table.align.get(column).copied().unwrap_or_default();
        let enabled = [
            row > 0,
            true,
            row > 0,
            row > 1,
            row > 0 && row + 1 < rows,
            true,
            true,
            width > 1,
            column > 0,
            column + 1 < width,
            align != Align::Left,
            align != Align::Center,
            align != Align::Right,
        ];
        Some(TableMenu {
            at: (block.first, row, column),
            items: TABLE_MENU.into_iter().zip(enabled).collect(),
        })
    }

    /// Runs entry `item` of a cell's menu (`menuItems` of the desktop widget). Returns whether
    /// the note changed.
    pub fn table_menu_run(&mut self, menu: &TableMenu, item: usize, now: u64) -> bool {
        let (first, row, column) = menu.at;
        if self.mode != Mode::Live || !menu.items.get(item).is_some_and(|(_, enabled)| *enabled) {
            return false;
        }
        let Some(block) = self.table_of(first).filter(|block| block.first == first) else { return false };
        let Some(mut table) = self.table_model(block) else { return false };
        let width = table.width();
        if row >= table.rows.len() || column >= width {
            return false;
        }
        let blank = vec![String::new(); width];
        let mut focus = (row, column);
        match item {
            0 => table.rows.insert(row, blank),
            1 => {
                table.rows.insert(row + 1, blank);
                focus.0 = row + 1;
            }
            2 => {
                table.rows.remove(row);
                focus.0 = row.min(table.rows.len() - 1);
            }
            3 | 4 => {
                let other = if item == 3 { row - 1 } else { row + 1 };
                table.rows.swap(row, other);
                focus.0 = other;
            }
            5 | 6 => {
                let at = if item == 5 { column } else { column + 1 };
                for cells in &mut table.rows {
                    cells.insert(at, String::new());
                }
                table.align.insert(at, Align::Left);
                focus.1 = at;
            }
            7 => {
                for cells in &mut table.rows {
                    cells.remove(column);
                }
                table.align.remove(column);
                focus.1 = column.min(width - 2);
            }
            8 | 9 => {
                let other = if item == 8 { column - 1 } else { column + 1 };
                for cells in &mut table.rows {
                    cells.swap(column, other);
                }
                table.align.swap(column, other);
                focus.1 = other;
            }
            10 => table.align[column] = Align::Left,
            11 => table.align[column] = Align::Center,
            12 => table.align[column] = Align::Right,
            _ => return false,
        }
        let revision = self.revision;
        // Out of the cell first: the model above already holds what was typed in it.
        self.sel = Selection::caret(self.line_start(first));
        self.table_commit(block, &table, now);
        self.focus_cell(first, focus.0, focus.1, Arrive::End);
        self.after_motion(false);
        self.ensure_caret_visible();
        self.refresh_find();
        self.revision != revision
    }

    /// Whether `line` is a line of a table (v2 V5).
    pub fn in_table(&mut self, line: usize) -> bool {
        line < self.lines.len() && self.table_of(line).is_some()
    }

    /// The table holding `line`, written with its columns padded to one width: `(from, to,
    /// text)` in chars, to replace. `None` outside a table or when it is aligned already.
    pub fn aligned_table_at(&mut self, line: usize) -> Option<(usize, usize, String)> {
        if line >= self.lines.len() {
            return None;
        }
        let block = self.table_of(line)?;
        let from = self.line_start(block.first);
        let to = self.line_start(block.last) + self.line_len(block.last);
        let source = self.rope.slice(from..to).to_string();
        let table = crate::tables::find_markdown_tables(&source).into_iter().next()?;
        let aligned = crate::tables::aligned_table(&table);
        let end = from + source[..table.to].chars().count();
        let start = from + source[..table.from].chars().count();
        (aligned != source[table.from..table.to]).then_some((start, end, aligned))
    }

    /// Where the table holding `line` ends (the end of its last line, in chars) and how many
    /// columns its header has.
    pub fn table_end(&mut self, line: usize) -> Option<(usize, usize)> {
        if line >= self.lines.len() {
            return None;
        }
        let block = self.table_of(line)?;
        let columns = crate::tables::cell_ranges(&self.line_text(block.first)).len().max(1);
        Some((self.line_start(block.last) + self.line_len(block.last), columns))
    }

    /// Tab / Shift-Tab in a table's source (v2 V5): where the next (previous) cell's text
    /// starts, from char offset `at`; the separator row is skipped. `None` past the table's ends.
    pub fn table_cell_step(&mut self, at: usize, forward: bool) -> Option<usize> {
        let line = self.rope.char_to_line(at.min(self.rope.len_chars()));
        let block = self.table_of(line)?;
        let col_bytes = |editor: &Self, line: usize, chars: usize| -> usize {
            editor.line_text(line).chars().take(chars).map(char::len_utf8).sum()
        };
        let here = col_bytes(self, line, at - self.line_start(line));
        let cells = |editor: &Self, line: usize| -> Vec<usize> {
            if line == block.first + 1 {
                return Vec::new();
            }
            let text = editor.line_text(line);
            crate::tables::cell_ranges(&text)
                .into_iter()
                .map(|range| text[..range.start].chars().count())
                .collect()
        };
        let to_offset = |editor: &Self, line: usize, col: usize| editor.line_start(line) + col;
        let current = cells(self, line);
        let col = self.line_text(line)[..here].chars().count();
        // The cell the offset is in: the last one starting at or before it.
        let index = current.iter().rposition(|start| *start <= col);
        if forward {
            let next = index.map_or(0, |i| i + 1);
            if let Some(start) = current.get(next) {
                return Some(to_offset(self, line, *start));
            }
            let mut below = line + 1;
            while below <= block.last {
                if let Some(start) = cells(self, below).first() {
                    return Some(to_offset(self, below, *start));
                }
                below += 1;
            }
            None
        } else {
            if let Some(i) = index
                && i > 0
                && let Some(start) = current.get(i - 1)
            {
                return Some(to_offset(self, line, *start));
            }
            let mut above = line;
            while above > block.first {
                above -= 1;
                if let Some(start) = cells(self, above).last() {
                    return Some(to_offset(self, above, *start));
                }
            }
            None
        }
    }
}
