//! Folding (E12): `codeFolding()` and `foldGutter()` of `@codemirror/language` over the folds
//! `@codemirror/lang-markdown` offers.
//!
//! What folds (`foldable`): a heading folds its section, up to the next heading of its level or
//! above (`headerIndent`); any other line folds the outermost block that starts on it and goes
//! on below it (`foldNodeProp`: list items with what is nested in them, quotes, code blocks,
//! tables, paragraphs of several lines). A fold runs from the end of its first line to the end
//! of the block, so the first line stays and the lines under it are hidden; `…` follows it.
//!
//! As in `foldState`: folds move with edits, a deletion that touches one removes it, and so does
//! the caret arriving inside one. ← and → step over a fold in one go, ↑ and ↓ skip its lines.

use super::scan::LineKind;
use super::{Editor, Selection};

/// Where CodeMirror's position mapping puts `pos` after `remove` chars at `at` became `insert`
/// chars (`ChangeSet.mapPos`): the start of a replaced range stays before the new text, its end
/// after it, and inside it or at a bare insertion `assoc` decides.
fn map_pos(pos: usize, at: usize, remove: usize, insert: usize, assoc: i8) -> usize {
    let end = at + remove;
    if pos < at {
        pos
    } else if pos > end {
        pos - remove + insert
    } else {
        let side = if remove == 0 {
            assoc
        } else if pos == at {
            -1
        } else if pos == end {
            1
        } else {
            assoc
        };
        if side < 0 { at } else { at + insert }
    }
}

impl Editor {
    /// The folded ranges, in chars, as `(from, to)`.
    pub fn folds(&self) -> &[(usize, usize)] {
        &self.folds
    }

    fn line_end(&self, line: usize) -> usize {
        self.line_start(line) + self.line_len(line)
    }

    /// `foldable` for `line`: the range a fold there would hide, if any.
    pub fn foldable(&mut self, line: usize) -> Option<(usize, usize)> {
        let last = match self.lines[line].kind {
            LineKind::Heading(level) => self.section_end(line, level),
            _ => self.block_end(line),
        }?;
        (last > line).then(|| (self.line_end(line), self.line_end(last)))
    }

    /// `findSectionEnd`: the last line before the next heading of `level` or above that is not
    /// blank.
    fn section_end(&self, line: usize, level: u8) -> Option<usize> {
        let mut last = line;
        for at in line + 1..self.lines.len() {
            match self.lines[at].kind {
                LineKind::Heading(other) if other <= level => break,
                LineKind::Blank => {}
                _ => last = at,
            }
        }
        Some(last)
    }

    /// The last line of the outermost block that starts on `line` (`syntaxFolding`).
    fn block_end(&mut self, line: usize) -> Option<usize> {
        let count = self.lines.len();
        let kind_at = |editor: &Self, at: usize| editor.lines[at].kind;
        let previous = line.checked_sub(1).map(|at| kind_at(self, at));
        match kind_at(self, line) {
            LineKind::ListItem { .. } | LineKind::Task { .. } => {
                // The item and everything indented under it, blank lines inside included.
                let depth = self.lines[line].depth;
                let mut last = line;
                for at in line + 1..count {
                    let record = self.lines[at];
                    let inside = match record.kind {
                        LineKind::Blank => continue,
                        LineKind::ListItem { .. } | LineKind::Task { .. } => record.depth > depth,
                        _ => record.carry.lists.depth() >= usize::from(depth),
                    };
                    if !inside {
                        break;
                    }
                    last = at;
                }
                Some(last)
            }
            LineKind::Quote if previous != Some(LineKind::Quote) => {
                // The quote, and a paragraph's lazy continuation lines after it.
                let mut last = line;
                while last + 1 < count
                    && matches!(kind_at(self, last + 1), LineKind::Quote | LineKind::Paragraph)
                {
                    last += 1;
                }
                Some(last)
            }
            LineKind::FenceOpen => {
                let mut last = line;
                while last + 1 < count {
                    last += 1;
                    if kind_at(self, last) == LineKind::FenceClose {
                        break;
                    }
                }
                Some(last)
            }
            LineKind::TableRow => {
                let block = self.table_of(line)?;
                (block.first == line).then_some(block.last)
            }
            LineKind::Paragraph | LineKind::Embed
                if previous.is_none_or(|kind| {
                    matches!(
                        kind,
                        LineKind::Blank | LineKind::Heading(_) | LineKind::FenceClose | LineKind::Rule
                    )
                }) =>
            {
                let mut last = line;
                while last + 1 < count
                    && matches!(kind_at(self, last + 1), LineKind::Paragraph | LineKind::Embed)
                {
                    last += 1;
                }
                Some(last)
            }
            _ => None,
        }
    }

    /// `findFold`: the fold that starts on `line`, the first one when several do.
    pub fn fold_on(&self, line: usize) -> Option<(usize, usize)> {
        if self.folds.is_empty() {
            return None;
        }
        let (from, to) = (self.line_start(line), self.line_end(line));
        self.folds.iter().copied().filter(|&(start, _)| start >= from && start <= to).min()
    }

    /// For a line hidden by a fold: the fold's first line and its last hidden line (the
    /// outermost fold, when they nest).
    pub(crate) fn hidden_by(&self, line: usize) -> Option<(usize, usize)> {
        if self.folds.is_empty() {
            return None;
        }
        let start = self.line_start(line);
        let mut found: Option<(usize, usize)> = None;
        for &(from, to) in &self.folds {
            if start > from && start <= to {
                let span = (self.rope.char_to_line(from), self.rope.char_to_line(to));
                if found.is_none_or(|(head, _)| span.0 < head) {
                    found = Some(span);
                }
            }
        }
        found
    }

    /// The first line from `line` down that is shown.
    pub(crate) fn shown_from(&self, line: usize) -> Option<usize> {
        let mut line = line;
        while line < self.lines.len() {
            match self.hidden_by(line) {
                Some((_, last)) => line = last + 1,
                None => return Some(line),
            }
        }
        None
    }

    /// The first line from `line` up that is shown.
    pub(crate) fn shown_upto(&self, line: usize) -> usize {
        let mut line = line;
        while let Some((head, _)) = self.hidden_by(line) {
            line = head;
        }
        line
    }

    fn add_fold(&mut self, range: (usize, usize)) {
        if !self.folds.contains(&range) {
            self.folds.push(range);
            self.folds.sort_unstable();
        }
        self.layouts_changed_for_folds();
    }

    fn remove_fold(&mut self, range: (usize, usize)) {
        self.folds.retain(|fold| *fold != range);
        self.layouts_changed_for_folds();
    }

    /// The view after the set of folds changed: the top row must be one that is shown.
    fn layouts_changed_for_folds(&mut self) {
        self.clamp_top();
    }

    /// `foldCode`: folds what can be folded on the caret's line.
    pub fn fold_at_caret(&mut self) -> bool {
        let line = self.rope.char_to_line(self.sel.head);
        match self.foldable(line) {
            Some(range) => {
                self.add_fold(range);
                true
            }
            None => false,
        }
    }

    /// `unfoldCode`: unfolds the fold on the caret's line.
    pub fn unfold_at_caret(&mut self) -> bool {
        let line = self.rope.char_to_line(self.sel.head);
        match self.fold_on(line) {
            Some(range) => {
                self.remove_fold(range);
                true
            }
            None => false,
        }
    }

    /// A click on the gutter beside `line`: unfolds the fold there, or folds what can be.
    pub fn toggle_fold(&mut self, line: usize) -> bool {
        if let Some(range) = self.fold_on(line) {
            self.remove_fold(range);
            return true;
        }
        match self.foldable(line) {
            Some(range) => {
                self.add_fold(range);
                true
            }
            None => false,
        }
    }

    /// `foldAll`: folds every fold that is not inside another, top to bottom. The caret, if it
    /// ends up hidden, goes to the end of its fold's first line.
    pub fn fold_all(&mut self) -> bool {
        let mut line = 0;
        let mut any = false;
        while line < self.lines.len() {
            match self.foldable(line) {
                Some(range) => {
                    if !self.folds.contains(&range) {
                        self.folds.push(range);
                    }
                    any = true;
                    line = self.rope.char_to_line(range.1) + 1;
                }
                None => line += 1,
            }
        }
        self.folds.sort_unstable();
        let head = self.sel.head;
        if let Some(&(from, _)) = self.folds.iter().find(|&&(from, to)| head > from && head <= to) {
            self.sel = Selection::caret(from);
        }
        self.layouts_changed_for_folds();
        self.ensure_caret_visible();
        any
    }

    /// `unfoldAll`.
    pub fn unfold_all(&mut self) -> bool {
        let any = !self.folds.is_empty();
        self.folds.clear();
        self.layouts_changed_for_folds();
        any
    }

    /// What the gutter shows beside `line`: `Some(true)` folded (`›`, here `▸`), `Some(false)`
    /// foldable (`⌄`, here `▾`).
    pub fn fold_mark(&mut self, line: usize) -> Option<bool> {
        if self.fold_on(line).is_some() {
            return Some(true);
        }
        self.foldable(line).map(|_| false)
    }

    /// The line shown on row `y` of the viewport, if a line is there (the gutter beside it).
    pub fn line_at_row(&mut self, y: u16) -> Option<usize> {
        let hit = self.hit_at_cell(0, i32::from(y));
        (!hit.below).then_some(hit.at.line)
    }

    /// Where the `…` after a folded line is drawn: the cell after the gap behind its last row.
    pub fn placeholder_x(layout: &super::Layout) -> u16 {
        let last = layout.rows.iter().rposition(|row| !row.virt).unwrap_or(0);
        layout.row_width(last) as u16 + 1
    }

    /// A click on the `…` after a folded line unfolds it (the placeholder's click handler).
    pub fn unfold_at_cell(&mut self, x: u16, y: u16) -> bool {
        let hit = self.hit_at_cell(x, i32::from(y));
        if hit.below {
            return false;
        }
        let Some(range) = self.fold_on(hit.at.line) else { return false };
        let layout = self.layout(hit.at.line);
        let last = layout.rows.iter().rposition(|row| !row.virt).unwrap_or(0);
        if hit.at.row != last || x != Self::placeholder_x(&layout) {
            return false;
        }
        self.remove_fold(range);
        true
    }

    /// Keeps the folds in step with a change (`folded.map(tr.changes)`); a deletion that touches
    /// a fold removes it (`clearTouchedFolds` on a "delete" transaction).
    pub(crate) fn map_folds(&mut self, at: usize, remove: usize, insert: usize) {
        if self.folds.is_empty() {
            return;
        }
        let end = at + remove;
        self.folds.retain(|&(from, to)| remove == 0 || !(from < end && to > at));
        for fold in &mut self.folds {
            *fold = (map_pos(fold.0, at, remove, insert, 1), map_pos(fold.1, at, remove, insert, -1));
        }
        self.folds.retain(|&(from, to)| from < to);
        self.folds.sort_unstable();
        self.folds.dedup();
    }

    /// A fold the caret is inside of is unfolded (`clearTouchedFolds(folded, head)`). The end of
    /// a fold counts as inside: here that position is on a hidden line.
    pub(crate) fn settle_folds(&mut self) {
        if self.folds.is_empty() {
            return;
        }
        let head = self.sel.head;
        let before = self.folds.len();
        self.folds.retain(|&(from, to)| !(head > from && head <= to));
        if self.folds.len() != before {
            self.layouts_changed_for_folds();
        }
    }

    /// A caret position from ← / → or a jump that lands in a fold leaves it the way it was
    /// going: back to the fold's start, on past its end.
    pub(crate) fn skip_folds(&self, head: usize, forward: bool) -> usize {
        let mut head = head;
        while let Some(&(from, to)) = self.folds.iter().find(|&&(from, to)| head > from && head <= to) {
            head = if forward && to < self.rope.len_chars() { to + 1 } else { from };
            if !forward || head == from {
                break;
            }
        }
        head
    }
}

#[cfg(test)]
mod tests {
    use super::map_pos;

    #[test]
    fn positions_map_as_codemirror_maps_them() {
        // An insertion at the position: assoc decides.
        assert_eq!(map_pos(5, 5, 0, 3, 1), 8);
        assert_eq!(map_pos(5, 5, 0, 3, -1), 5);
        // A replaced range: its start stays before, its end goes after, inside follows assoc.
        assert_eq!(map_pos(5, 5, 2, 3, 1), 5);
        assert_eq!(map_pos(7, 5, 2, 3, -1), 8);
        assert_eq!(map_pos(6, 5, 2, 0, -1), 5);
        assert_eq!(map_pos(9, 5, 2, 0, 1), 7);
        assert_eq!(map_pos(2, 5, 2, 0, 1), 2);
    }
}
