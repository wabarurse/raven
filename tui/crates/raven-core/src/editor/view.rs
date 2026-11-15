//! The view of the segment map: which visual row holds a source offset, which offset a cell
//! holds, and the rows a viewport shows. Motion, selection painting and mouse hits all go through
//! the functions here and the line layouts behind them (`layout.rs`), which is what keeps ↑ / ↓
//! and clicks right on wrapped lines, hidden markers and wide characters.

use std::rc::Rc;

use super::inline::{Glyph, Link};
use super::layout::{Layout, Seg};
use super::scan::LineKind;
use super::{Editor, Mode, RowPos};

/// One screen row of the editor.
#[derive(Clone, Debug)]
pub struct ViewRow {
    pub line: usize,
    /// Index of this visual row within its line (0 for the first).
    pub row: usize,
    pub kind: LineKind,
    /// The line's layout; this row is `layout.rows[row]`.
    pub layout: Rc<Layout>,
    /// Selected cells, end exclusive. Includes one cell for a selected line break.
    pub selected: Option<(u16, u16)>,
    /// Cells of find matches on this row, end exclusive.
    pub matches: Vec<(u16, u16)>,
    /// The fold gutter beside the line's first row (E12): `Some(true)` for a folded line. The
    /// desktop shows its gutter only under the pointer; a terminal marks folded lines, and a
    /// click beside any line folds or unfolds it.
    pub fold: Option<bool>,
    /// The line is folded and this is its last row of text: `…` follows it.
    pub folded: bool,
}

impl ViewRow {
    /// The text as drawn (tabs expanded, hanging indent included).
    pub fn text(&self) -> String {
        self.layout.row_text(self.row)
    }
    pub fn segs(&self) -> &[Seg] {
        self.layout.row_segs(self.row)
    }
    /// Cells before the first segment.
    pub fn lead(&self) -> u16 {
        self.layout.rows[self.row].lead
    }
    /// A row that holds no source (the rule under a first-level heading).
    pub fn is_virtual(&self) -> bool {
        self.layout.rows[self.row].virt
    }
    /// For a row kept for the line's embed (M5): which one, counted from the top of the picture.
    pub fn embed_row(&self) -> Option<u16> {
        self.layout.embed_row(self.row)
    }
}

/// What the widget paints: the visible rows and where the terminal's cursor goes.
#[derive(Clone, Debug, Default)]
pub struct View {
    pub rows: Vec<ViewRow>,
    /// `(x, y)` in cells, or `None` when the caret is scrolled out of sight or the note is
    /// being read.
    pub cursor: Option<(u16, u16)>,
}

/// What a cell of the viewport holds.
pub(crate) struct Hit {
    pub offset: usize,
    /// The offset is a wrap boundary that belongs to the end of this row.
    pub sticks: bool,
    /// A task box under the cell: its checked state and its source range.
    pub checkbox: Option<(bool, usize, usize)>,
    /// A rendered link under the cell (K3).
    pub link: Option<Link>,
    /// The row the cell is on.
    pub at: RowPos,
    /// The cell is under the note's last row.
    pub below: bool,
    /// On the block of a note embed (K8): the note its title opens, or `Some(None)` for a row
    /// of the block that does nothing.
    pub embed: Option<Option<String>>,
}

impl Editor {
    /// The row holding char offset `pos`, and the caret's cell column in it.
    pub(crate) fn locate(&mut self, pos: usize, stick_end: bool) -> (RowPos, usize) {
        let line = self.rope.char_to_line(pos);
        let offset = (pos - self.line_start(line)) as u32;
        let layout = self.layout(line);
        let row = layout.row_of(offset, stick_end);
        (RowPos { line, row }, layout.col_of(row, offset))
    }

    /// The caret is on the first row of the document (↑ from here leaves the text).
    pub fn caret_on_first_row(&mut self) -> bool {
        self.locate(self.sel.head, self.stick_end).0 == RowPos::default()
    }

    pub(crate) fn row_before(&mut self, at: RowPos) -> Option<RowPos> {
        if at.row > 0 {
            return Some(RowPos { line: at.line, row: at.row - 1 });
        }
        let line = self.shown_upto(at.line.checked_sub(1)?);
        Some(RowPos { line, row: self.layout(line).rows.len() - 1 })
    }

    pub(crate) fn row_after(&mut self, at: RowPos) -> Option<RowPos> {
        if at.row + 1 < self.layout(at.line).rows.len() {
            return Some(RowPos { line: at.line, row: at.row + 1 });
        }
        self.shown_from(at.line + 1).map(|line| RowPos { line, row: 0 })
    }

    /// Step `count` rows from `at` (negative is up), stopping at either end of the document.
    pub(crate) fn row_offset(&mut self, mut at: RowPos, count: i32) -> RowPos {
        for _ in 0..count.unsigned_abs() {
            let next = if count < 0 { self.row_before(at) } else { self.row_after(at) };
            match next {
                Some(next) => at = next,
                None => break,
            }
        }
        at
    }

    fn is_virtual(&mut self, at: RowPos) -> bool {
        self.layout(at.line).rows[at.row].virt
    }

    /// As [`Self::row_offset`], counting only rows the caret can rest on.
    pub(crate) fn caret_row_offset(&mut self, mut at: RowPos, count: i32) -> RowPos {
        for _ in 0..count.unsigned_abs() {
            let mut next = at;
            loop {
                let step = if count < 0 { self.row_before(next) } else { self.row_after(next) };
                match step {
                    Some(step) if self.is_virtual(step) => next = step,
                    Some(step) => {
                        at = step;
                        break;
                    }
                    None => return at,
                }
            }
        }
        at
    }

    /// The offset at cell `col` of a row, and whether it is a wrap boundary that belongs to the
    /// end of this row rather than the start of the next.
    pub(crate) fn offset_in_row(&mut self, at: RowPos, col: usize) -> (usize, bool) {
        let hit = self.hit_in_row(at, col);
        (hit.offset, hit.sticks)
    }

    fn hit_in_row(&mut self, at: RowPos, col: usize) -> Hit {
        let layout = self.layout(at.line);
        let start = self.line_start(at.line);
        let (offset, seg) = layout.offset_at(at.row, col);
        let row = layout.rows[at.row];
        let wraps_on = layout.rows.get(at.row + 1).is_some_and(|next| !next.virt);
        let checkbox = seg.and_then(|seg| match seg.glyph {
            Some(Glyph::Checkbox { checked }) => {
                Some((checked, start + seg.start as usize, start + seg.end as usize))
            }
            _ => None,
        });
        let on_text = seg.is_some();
        let link = if on_text { self.rendered_link(at.line, offset) } else { None };
        let embed = layout
            .embed
            .as_ref()
            .filter(|block| at.row >= block.head)
            .map(|block| block.note.clone().filter(|_| at.row == block.head));
        Hit {
            offset: start + offset as usize,
            // A table's rows all hold the whole line: none is the upper side of a wrap.
            sticks: !row.virt && offset == row.end && wraps_on && layout.table.is_none(),
            checkbox,
            link,
            at,
            below: false,
            embed,
        }
    }

    pub(crate) fn clamp_top(&mut self) {
        self.top.line = self.shown_upto(self.top.line.min(self.lines.len() - 1));
        self.top.row = self.top.row.min(self.layout(self.top.line).rows.len() - 1);
    }

    /// The last scroll position that still fills the viewport (no scrolling past the end).
    fn max_top(&mut self) -> RowPos {
        let last_line = self.shown_upto(self.lines.len() - 1);
        let last = RowPos { line: last_line, row: self.layout(last_line).rows.len() - 1 };
        self.row_offset(last, -(i32::from(self.height) - 1))
    }

    /// The line whose first row is at the top of the viewport (what a reopened note returns to).
    pub fn scroll_line(&self) -> usize {
        self.top.line
    }

    /// Scrolls so `line` is at the top, as far as the text allows; the caret does not move.
    pub fn set_scroll_line(&mut self, line: usize) {
        let line = line.min(self.lines.len() - 1);
        let target = RowPos { line, row: 0 };
        self.top = target.min(self.max_top());
    }

    pub(crate) fn scroll_by(&mut self, rows: i32) {
        self.clamp_top();
        let target = self.row_offset(self.top, rows);
        self.top = target.min(self.max_top());
    }

    /// `jump` of `surface.ts`: the caret goes to `at` and its row to the top of the viewport
    /// (following a link to a heading).
    pub fn jump(&mut self, at: usize) {
        self.set_selection(super::Selection::caret(at));
        let (caret, _) = self.locate(self.sel.head, self.stick_end);
        self.top = caret.min(self.max_top());
    }

    /// Scroll the least amount that brings the caret into the viewport.
    /// Scrolls the least amount that brings the cursor into view (v2 V5: after vim keys).
    pub fn keep_cursor_visible(&mut self) {
        self.ensure_caret_visible();
    }

    /// The lines of the first and last rows on screen.
    pub fn visible_lines(&mut self) -> (usize, usize) {
        self.clamp_top();
        let mut at = self.top;
        for _ in 1..self.height {
            match self.row_after(at) {
                Some(next) => at = next,
                None => break,
            }
        }
        (self.top.line, at.line)
    }

    pub(crate) fn ensure_caret_visible(&mut self) {
        self.clamp_top();
        let head = self.cursor_at.unwrap_or(self.sel.head).min(self.rope.len_chars());
        let (caret, _) = self.locate(head, self.stick_end && self.cursor_at.is_none());
        if caret < self.top {
            self.top = caret;
            return;
        }
        // Is the caret within `height` rows below the top? Each line has at least one row, so a
        // caret more than `height` lines down is out without laying anything out.
        let height = usize::from(self.height);
        let mut visible = false;
        if caret.line - self.top.line < height || !self.folds.is_empty() {
            let mut at = self.top;
            for _ in 0..height {
                if at == caret {
                    visible = true;
                    break;
                }
                match self.row_after(at) {
                    Some(next) => at = next,
                    None => break,
                }
            }
        }
        if !visible {
            self.top = self.row_offset(caret, -(i32::from(self.height) - 1));
        }
    }

    /// What is under a cell of the viewport. Rows below the last line resolve to the end of the
    /// document.
    pub(crate) fn hit_at_cell(&mut self, x: u16, y: i32) -> Hit {
        self.clamp_top();
        let mut at = self.top;
        if y < 0 {
            at = self.row_offset(at, y);
        } else {
            for _ in 0..y {
                match self.row_after(at) {
                    Some(next) => at = next,
                    None => {
                        return Hit {
                            offset: self.rope.len_chars(),
                            sticks: false,
                            checkbox: None,
                            link: None,
                            at,
                            below: true,
                            embed: None,
                        };
                    }
                }
            }
        }
        self.hit_in_row(at, usize::from(x))
    }

    /// The cells `from..to` (document offsets) take on a row, if any. `with_break` adds the cell
    /// that stands for a selected line break.
    fn cells_of(
        layout: &Layout,
        row: usize,
        line_start: usize,
        (from, to): (usize, usize),
        with_break: bool,
        width: u16,
    ) -> Option<(u16, u16)> {
        let info = layout.rows[row];
        if info.virt || from >= to {
            return None;
        }
        let (row_from, row_to) = (line_start + info.start as usize, line_start + info.end as usize);
        let (start, end) = (from.max(row_from), to.min(row_to));
        let last_row = layout.rows.get(row + 1).is_none_or(|next| next.virt);
        let line_break = with_break && last_row && from <= row_to && to > row_to;
        if start >= end && !line_break {
            return None;
        }
        let start = start.min(row_to);
        let start_col = layout.col_of(row, (start - line_start) as u32);
        let end_col = layout.col_of(row, (end.max(start) - line_start) as u32) + usize::from(line_break);
        let clip = |col: usize| col.min(usize::from(width)) as u16;
        (end_col > start_col).then(|| (clip(start_col), clip(end_col)))
    }

    /// The rows the viewport shows and the caret's cell.
    pub fn view(&mut self) -> View {
        self.clamp_top();
        let (caret, caret_col) = match self.cursor_at {
            Some(at) => self.locate(at.min(self.rope.len_chars()), false),
            None => self.locate(self.sel.head, self.stick_end),
        };
        let selection = (self.sel.from(), self.sel.to());
        let width = self.width;
        let show_caret = self.mode != Mode::Reading;
        let mut view = View { rows: Vec::with_capacity(usize::from(self.height)), cursor: None };
        let mut at = Some(self.top);
        while let Some(pos) = at
            && view.rows.len() < usize::from(self.height)
        {
            let layout = self.layout(pos.line);
            let line_start = self.line_start(pos.line);
            let selected = Self::cells_of(&layout, pos.row, line_start, selection, true, width);
            let info = layout.rows[pos.row];
            let matches = match &self.find {
                Some(find) if !info.virt => find
                    .matches_in(line_start + info.start as usize, line_start + info.end as usize)
                    .iter()
                    .filter_map(|&range| Self::cells_of(&layout, pos.row, line_start, range, false, width))
                    .collect(),
                _ => Vec::new(),
            };
            let first_text = layout.rows.iter().position(|row| !row.virt).unwrap_or(0);
            let fold = (pos.row == first_text && self.fold_on(pos.line).is_some()).then_some(true);
            let last_text = layout.rows.iter().rposition(|row| !row.virt).unwrap_or(0);
            let folded = pos.row == last_text && self.fold_on(pos.line).is_some();
            if pos == caret && show_caret {
                view.cursor = Some((caret_col.min(usize::from(width) - 1) as u16, view.rows.len() as u16));
            }
            view.rows.push(ViewRow {
                line: pos.line,
                row: pos.row,
                kind: self.lines[pos.line].kind,
                layout,
                selected,
                matches,
                fold,
                folded,
            });
            at = self.row_after(pos);
        }
        view
    }
}
