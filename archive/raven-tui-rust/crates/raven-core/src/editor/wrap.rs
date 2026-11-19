//! Soft wrap: one logical line → visual rows, in terminal cells.
//!
//! Rows break after whitespace when the line has any (word wrap), otherwise inside the word.
//! Whitespace that would overflow stays on its row and hangs past the edge, as in a browser's
//! `pre-wrap`, so a row never starts with the space that separated two words.

use unicode_segmentation::UnicodeSegmentation;
use unicode_width::UnicodeWidthStr;

/// Cells a tab advances to: the next multiple of this.
pub const TAB_WIDTH: usize = 4;

/// One visual row: a char range of the line (line break excluded).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Row {
    pub start: u32,
    pub end: u32,
}

fn cell_width(grapheme: &str, col: usize) -> usize {
    if grapheme == "\t" { TAB_WIDTH - col % TAB_WIDTH } else { grapheme.width() }
}

fn is_break_space(grapheme: &str) -> bool {
    grapheme == " " || grapheme == "\t"
}

/// Wrap `text` (one line, no line break) to `width` cells. Always returns at least one row.
pub fn wrap_line(text: &str, width: usize) -> Vec<Row> {
    wrap_line_hanging(text, width, 0)
}

/// As [`wrap_line`], with every row after the first `hang` cells narrower: the rows of a list
/// item continue under its text (E8), so they have that much less room.
pub fn wrap_line_hanging(text: &str, first_width: usize, hang: usize) -> Vec<Row> {
    let first_width = first_width.max(1);
    // Fast path: short ASCII lines are one row.
    if text.len() <= first_width && text.is_ascii() && !text.contains('\t') {
        return vec![Row { start: 0, end: text.len() as u32 }];
    }
    let rest_width = first_width.saturating_sub(hang).max(1);
    let mut width = first_width;
    let mut rows = Vec::new();
    let mut row_start = 0u32; // char offset
    let mut pos = 0u32; // char offset of the grapheme being placed
    let mut col = 0usize;
    // The last place this row may break: the char offset after a whitespace run, with the
    // iterator state needed to resume from there.
    let mut last_break: Option<u32> = None;
    let mut pending: Vec<(&str, u32)> = Vec::new(); // graphemes placed since `last_break`
    for grapheme in text.graphemes(true) {
        let chars = grapheme.chars().count() as u32;
        let space = is_break_space(grapheme);
        let w = cell_width(grapheme, col);
        if col + w > width && col > 0 && !space {
            match last_break {
                Some(at) if at > row_start => {
                    rows.push(Row { start: row_start, end: at });
                    width = rest_width;
                    row_start = at;
                    // Re-place what followed the break on the new row.
                    col = 0;
                    for (g, _) in &pending {
                        col += cell_width(g, col);
                    }
                    // A word longer than a whole row still has to break inside.
                    if col + cell_width(grapheme, col) > width && col > 0 {
                        rows.push(Row { start: row_start, end: pos });
                        width = rest_width;
                        row_start = pos;
                        col = 0;
                        pending.clear();
                    }
                }
                _ => {
                    rows.push(Row { start: row_start, end: pos });
                    width = rest_width;
                    row_start = pos;
                    col = 0;
                    pending.clear();
                }
            }
            last_break = None;
        }
        col += cell_width(grapheme, col);
        pos += chars;
        if space {
            last_break = Some(pos);
            pending.clear();
        } else {
            pending.push((grapheme, chars));
        }
    }
    rows.push(Row { start: row_start, end: pos });
    rows
}

/// The slice of `text` a row covers.
pub fn row_str(text: &str, row: Row) -> &str {
    let mut indices = text.char_indices().map(|(i, _)| i).chain(std::iter::once(text.len()));
    let start = indices.by_ref().nth(row.start as usize).unwrap_or(text.len());
    if row.end == row.start {
        return &text[start..start];
    }
    let end = indices.nth((row.end - row.start - 1) as usize).unwrap_or(text.len());
    &text[start..end]
}

/// The row as it is drawn: tabs expanded to spaces.
pub fn display(text: &str, row: Row) -> String {
    let slice = row_str(text, row);
    if !slice.contains('\t') {
        return slice.to_string();
    }
    let mut out = String::with_capacity(slice.len() + TAB_WIDTH);
    let mut col = 0;
    for grapheme in slice.graphemes(true) {
        let w = cell_width(grapheme, col);
        if grapheme == "\t" {
            out.extend(std::iter::repeat_n(' ', w));
        } else {
            out.push_str(grapheme);
        }
        col += w;
    }
    out
}

/// Cell column of char offset `at` (relative to the line) inside `row`.
pub fn col_of(text: &str, row: Row, at: u32) -> usize {
    let mut col = 0;
    let mut pos = row.start;
    for grapheme in row_str(text, row).graphemes(true) {
        if pos >= at {
            break;
        }
        col += cell_width(grapheme, col);
        pos += grapheme.chars().count() as u32;
    }
    col
}

/// Total cells the row occupies.
pub fn row_width(text: &str, row: Row) -> usize {
    col_of(text, row, row.end)
}

/// The char offset (relative to the line) of the grapheme boundary at cell `col`: the boundary
/// before the grapheme that covers the cell, or the row end when the cell is past the text.
pub fn offset_at_col(text: &str, row: Row, col: usize) -> u32 {
    let mut at = 0;
    let mut pos = row.start;
    for grapheme in row_str(text, row).graphemes(true) {
        let w = cell_width(grapheme, at);
        if col < at + w.max(1) {
            // The right half of a wide grapheme belongs to the boundary after it.
            return if w > 1 && col >= at + w.div_ceil(2) {
                pos + grapheme.chars().count() as u32
            } else {
                pos
            };
        }
        at += w;
        pos += grapheme.chars().count() as u32;
    }
    row.end
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rows(text: &str, width: usize) -> Vec<String> {
        wrap_line(text, width).into_iter().map(|row| row_str(text, row).to_string()).collect()
    }

    #[test]
    fn short_and_empty_lines_are_one_row() {
        assert_eq!(wrap_line("", 10), vec![Row { start: 0, end: 0 }]);
        assert_eq!(rows("hello", 10), ["hello"]);
        assert_eq!(rows("0123456789", 10), ["0123456789"]);
    }

    #[test]
    fn breaks_after_whitespace_and_keeps_the_space_on_the_upper_row() {
        assert_eq!(rows("the quick brown fox", 10), ["the quick ", "brown fox"]);
        assert_eq!(rows("aaaa bbbb cccc", 9), ["aaaa bbbb ", "cccc"]);
        assert_eq!(rows("aaaa bbbb cccc", 8), ["aaaa ", "bbbb ", "cccc"]);
    }

    #[test]
    fn a_word_longer_than_the_row_breaks_inside() {
        assert_eq!(rows("abcdefghij", 4), ["abcd", "efgh", "ij"]);
        assert_eq!(rows("ab cdefghijkl", 4), ["ab ", "cdef", "ghij", "kl"]);
    }

    #[test]
    fn rows_after_the_first_are_narrower_by_the_hanging_indent() {
        let text = "- one two three four five six";
        let wrapped: Vec<String> =
            wrap_line_hanging(text, 12, 2).into_iter().map(|row| row_str(text, row).to_string()).collect();
        assert_eq!(wrapped, ["- one two ", "three four ", "five six"]);
        // A hang as wide as the row still leaves one cell to make progress in.
        assert_eq!(wrap_line_hanging("abcdef", 3, 3).len(), 4);
    }

    #[test]
    fn rows_cover_the_line_exactly_once() {
        for text in [
            "",
            "a",
            "one two  three   four",
            "日本語のテキストを折り返す",
            "tab\tseparated\tcells here",
            "e\u{301}e\u{301}e\u{301} x",
        ] {
            for width in 1..12 {
                let wrapped = wrap_line(text, width);
                assert_eq!(wrapped[0].start, 0);
                assert_eq!(wrapped.last().unwrap().end as usize, text.chars().count());
                for pair in wrapped.windows(2) {
                    assert_eq!(pair[0].end, pair[1].start, "{text:?} at {width}");
                    assert!(pair[0].end > pair[0].start, "{text:?} at {width}");
                }
            }
        }
    }

    #[test]
    fn wide_and_combining_graphemes_measure_in_cells() {
        assert_eq!(rows("日本語のテキスト", 6), ["日本語", "のテキ", "スト"]);
        let text = "e\u{301}x";
        let row = wrap_line(text, 10)[0];
        assert_eq!(row_width(text, row), 2);
        assert_eq!(col_of(text, row, 2), 1);
        assert_eq!(offset_at_col(text, row, 1), 2);
    }

    #[test]
    fn columns_round_trip_and_tabs_expand() {
        let text = "a\tb";
        let row = wrap_line(text, 20)[0];
        assert_eq!(display(text, row), "a   b");
        assert_eq!(col_of(text, row, 2), 4);
        assert_eq!(offset_at_col(text, row, 4), 2);
        assert_eq!(offset_at_col(text, row, 2), 1);
        assert_eq!(offset_at_col(text, row, 99), 3);
        let wide = "日本";
        let row = wrap_line(wide, 20)[0];
        assert_eq!(offset_at_col(wide, row, 0), 0);
        assert_eq!(offset_at_col(wide, row, 1), 1);
        assert_eq!(offset_at_col(wide, row, 2), 1);
    }
}
