//! The segment map for source mode: which visual row holds a source offset, which offset a cell
//! holds, and the rows a viewport shows. Motion, selection painting and mouse hits all go through
//! the functions here, which is what keeps ↑ / ↓ and clicks right on wrapped lines.

use super::scan::LineKind;
use super::wrap;
use super::{Editor, RowPos};

/// One screen row of the editor.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ViewRow {
    pub line: usize,
    /// Index of this visual row within its line (0 for the first).
    pub row: usize,
    pub kind: LineKind,
    /// The text as drawn (tabs expanded).
    pub text: String,
    /// Selected cells, end exclusive. Includes one cell for a selected line break.
    pub selected: Option<(u16, u16)>,
}

/// What the widget paints: the visible rows and where the terminal's cursor goes.
#[derive(Clone, Debug, PartialEq, Eq, Default)]
pub struct View {
    pub rows: Vec<ViewRow>,
    /// `(x, y)` in cells, or `None` when the caret is scrolled out of sight.
    pub cursor: Option<(u16, u16)>,
}

impl Editor {
    /// The row holding char offset `pos`, and the caret's cell column in it.
    pub(crate) fn locate(&mut self, pos: usize, stick_end: bool) -> (RowPos, usize) {
        let line = self.rope.char_to_line(pos);
        let offset = (pos - self.line_start(line)) as u32;
        let rows = self.rows(line);
        let mut row = rows.iter().rposition(|row| row.start <= offset).unwrap_or(0);
        if stick_end && row > 0 && rows[row].start == offset {
            row -= 1;
        }
        let col = wrap::col_of(&self.line_text(line), rows[row], offset);
        (RowPos { line, row }, col)
    }

    pub(crate) fn row_before(&mut self, at: RowPos) -> Option<RowPos> {
        if at.row > 0 {
            return Some(RowPos { line: at.line, row: at.row - 1 });
        }
        let line = at.line.checked_sub(1)?;
        Some(RowPos { line, row: self.rows(line).len() - 1 })
    }

    pub(crate) fn row_after(&mut self, at: RowPos) -> Option<RowPos> {
        if at.row + 1 < self.rows(at.line).len() {
            return Some(RowPos { line: at.line, row: at.row + 1 });
        }
        (at.line + 1 < self.lines.len()).then_some(RowPos { line: at.line + 1, row: 0 })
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

    /// The offset at cell `col` of a row, and whether it is a wrap boundary that belongs to the
    /// end of this row rather than the start of the next.
    pub(crate) fn offset_in_row(&mut self, at: RowPos, col: usize) -> (usize, bool) {
        let rows = self.rows(at.line);
        let row = rows[at.row];
        let offset = wrap::offset_at_col(&self.line_text(at.line), row, col);
        let sticks = offset == row.end && at.row + 1 < rows.len();
        (self.line_start(at.line) + offset as usize, sticks)
    }

    fn clamp_top(&mut self) {
        self.top.line = self.top.line.min(self.lines.len() - 1);
        self.top.row = self.top.row.min(self.rows(self.top.line).len() - 1);
    }

    /// The last scroll position that still fills the viewport (no scrolling past the end).
    fn max_top(&mut self) -> RowPos {
        let last_line = self.lines.len() - 1;
        let last = RowPos { line: last_line, row: self.rows(last_line).len() - 1 };
        self.row_offset(last, -(i32::from(self.height) - 1))
    }

    pub(crate) fn scroll_by(&mut self, rows: i32) {
        self.clamp_top();
        let target = self.row_offset(self.top, rows);
        self.top = target.min(self.max_top());
    }

    /// Scroll the least amount that brings the caret into the viewport.
    pub(crate) fn ensure_caret_visible(&mut self) {
        self.clamp_top();
        let (caret, _) = self.locate(self.sel.head, self.stick_end);
        if caret < self.top {
            self.top = caret;
            return;
        }
        // Is the caret within `height` rows below the top? Each line has at least one row, so a
        // caret more than `height` lines down is out without wrapping anything.
        let height = usize::from(self.height);
        let mut visible = false;
        if caret.line - self.top.line < height {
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

    /// The offset under a cell of the viewport, and its wrap affinity. Rows below the last line
    /// resolve to the end of the document.
    pub(crate) fn offset_at_cell(&mut self, x: u16, y: i32) -> (usize, bool) {
        self.clamp_top();
        let mut at = self.top;
        if y < 0 {
            at = self.row_offset(at, y);
        } else {
            for _ in 0..y {
                match self.row_after(at) {
                    Some(next) => at = next,
                    None => return (self.rope.len_chars(), false),
                }
            }
        }
        self.offset_in_row(at, usize::from(x))
    }

    /// The rows the viewport shows and the caret's cell.
    pub fn view(&mut self) -> View {
        self.clamp_top();
        let (caret, caret_col) = self.locate(self.sel.head, self.stick_end);
        let (from, to) = (self.sel.from(), self.sel.to());
        let width = self.width;
        let mut view = View { rows: Vec::with_capacity(usize::from(self.height)), cursor: None };
        let mut at = Some(self.top);
        let mut cached_line: Option<(usize, String)> = None;
        while let Some(pos) = at
            && view.rows.len() < usize::from(self.height)
        {
            if cached_line.as_ref().is_none_or(|(line, _)| *line != pos.line) {
                cached_line = Some((pos.line, self.line_text(pos.line)));
            }
            let text = &cached_line.as_ref().expect("line text cached above").1;
            let rows = self.rows(pos.line);
            let row = rows[pos.row];
            let line_start = self.line_start(pos.line);
            let (row_from, row_to) = (line_start + row.start as usize, line_start + row.end as usize);
            let selected = (from < to)
                .then(|| {
                    let (start, end) = (from.max(row_from), to.min(row_to));
                    // A selected line break is drawn as one cell after the last row of its line.
                    let line_break = pos.row + 1 == rows.len() && from <= row_to && to > row_to;
                    if start >= end && !line_break {
                        return None;
                    }
                    let start_col = wrap::col_of(text, row, (start.min(row_to) - line_start) as u32);
                    let end_col = wrap::col_of(text, row, (end.max(start.min(row_to)) - line_start) as u32)
                        + usize::from(line_break);
                    let clip = |col: usize| col.min(usize::from(width)) as u16;
                    (end_col > start_col).then(|| (clip(start_col), clip(end_col)))
                })
                .flatten();
            if pos == caret {
                view.cursor = Some((caret_col.min(usize::from(width) - 1) as u16, view.rows.len() as u16));
            }
            view.rows.push(ViewRow {
                line: pos.line,
                row: pos.row,
                kind: self.lines[pos.line].kind,
                text: wrap::display(text, row),
                selected,
            });
            at = self.row_after(pos);
        }
        view
    }
}
