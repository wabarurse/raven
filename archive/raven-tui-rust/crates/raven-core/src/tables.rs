//! Markdown tables — a port of `shared/notesEngine/src/tables.ts`: where a row splits into
//! cells, which lines of a note are a table, and the text a table is written back as (E14).
//! The editor's grid edits cells in place and rewrites the table through [`serialize_table`], so
//! a note keeps the same GFM the desktop writes.
//!
//! Offsets are byte offsets on a character boundary (the TypeScript's are UTF-16 units).

use std::ops::Range;

use crate::text::{is_js_space, js_trim};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum Align {
    #[default]
    Left,
    Center,
    Right,
}

impl Align {
    pub const fn name(self) -> &'static str {
        match self {
            Align::Left => "left",
            Align::Center => "center",
            Align::Right => "right",
        }
    }

    /// The cell of the separator row that says so.
    pub const fn separator(self) -> &'static str {
        match self {
            Align::Left => "---",
            Align::Center => ":---:",
            Align::Right => "---:",
        }
    }
}

/// `MarkdownTable`: the source range, the rows (the header first) and each column's alignment.
#[derive(Clone, Debug, PartialEq, Eq, Default)]
pub struct MarkdownTable {
    pub from: usize,
    pub to: usize,
    pub rows: Vec<Vec<String>>,
    pub align: Vec<Align>,
}

impl MarkdownTable {
    /// Columns the table is written with: the widest row, or the separator's count.
    pub fn width(&self) -> usize {
        self.rows.iter().map(Vec::len).max().unwrap_or(0).max(self.align.len())
    }

    /// `clone()` of `editableTables.ts`: every row and the alignment padded or cut to `width`.
    pub fn squared(&self) -> MarkdownTable {
        let width = self.width();
        let rows = self
            .rows
            .iter()
            .map(|row| (0..width).map(|i| row.get(i).cloned().unwrap_or_default()).collect())
            .collect();
        let align = (0..width).map(|i| self.align.get(i).copied().unwrap_or_default()).collect();
        MarkdownTable { from: self.from, to: self.to, rows, align }
    }
}

/// The cells of a row as byte ranges of `text`, each trimmed. An empty cell is an empty range
/// placed one blank into its gap when there is one (`|  |` → between the two blanks), which is
/// where the editor's caret rests in it.
pub fn cell_ranges(text: &str) -> Vec<Range<usize>> {
    // `text.trim().replace(/^\|/, '').replace(/(?<!\\)\|$/, '')`
    let trimmed = js_trim(text);
    let mut start = trimmed.as_ptr() as usize - text.as_ptr() as usize;
    let mut end = start + trimmed.len();
    if text[start..end].starts_with('|') {
        start += 1;
    }
    if text[start..end].ends_with('|') && !text[start..end - 1].ends_with('\\') {
        end -= 1;
    }
    let value = &text[start..end];
    let mut cells = Vec::new();
    let mut cell_start = 0;
    let (mut code, mut brackets) = (false, 0usize);
    let mut chars = value.char_indices().peekable();
    while let Some((at, c)) = chars.next() {
        if c == '\\' && chars.peek().is_some() {
            chars.next();
            continue;
        }
        if c == '`' {
            code = !code;
        }
        if !code && value[at..].starts_with("[[") {
            brackets += 1;
        }
        if !code && value[at..].starts_with("]]") {
            brackets = brackets.saturating_sub(1);
        }
        if c == '|' && !code && brackets == 0 {
            cells.push(cell_start..at);
            cell_start = at + 1;
        }
    }
    cells.push(cell_start..value.len());
    cells
        .into_iter()
        .map(|cell| {
            let raw = &value[cell.clone()];
            let inner = js_trim(raw);
            if inner.is_empty() {
                let gap = raw.chars().next().filter(|c| is_js_space(*c)).map_or(0, char::len_utf8);
                let at = start + cell.start + gap;
                at..at
            } else {
                let from = start + cell.start + (inner.as_ptr() as usize - raw.as_ptr() as usize);
                from..from + inner.len()
            }
        })
        .collect()
}

/// `splitTableRow`.
pub fn split_table_row(text: &str) -> Vec<String> {
    cell_ranges(text).into_iter().map(|range| text[range].to_owned()).collect()
}

/// `/^:?-{3,}:?$/`
fn is_separator_cell(cell: &str) -> bool {
    let dashes = cell.strip_prefix(':').unwrap_or(cell);
    let dashes = dashes.strip_suffix(':').unwrap_or(dashes);
    dashes.len() >= 3 && dashes.bytes().all(|b| b == b'-')
}

/// The line under a header: every cell of it is dashes with optional colons. Its alignments.
pub fn separator_row(text: &str) -> Option<Vec<Align>> {
    let cells = cell_ranges(text);
    let mut align = Vec::with_capacity(cells.len());
    for range in cells {
        let cell = &text[range];
        if !is_separator_cell(cell) {
            return None;
        }
        align.push(match (cell.starts_with(':'), cell.ends_with(':')) {
            (true, true) => Align::Center,
            (_, true) => Align::Right,
            _ => Align::Left,
        });
    }
    Some(align)
}

/// `/^\s*(`{3,}|~{3,})/`: the fence marker a line starts with.
fn fence_marker(line: &str) -> Option<&str> {
    let rest = line.trim_start_matches(is_js_space);
    let first = rest.chars().next().filter(|c| matches!(c, '`' | '~'))?;
    let len = rest.chars().take_while(|c| *c == first).count();
    (len >= 3).then(|| &rest[..len])
}

/// A line that goes on a table's body: not blank, and holding a `|`.
pub fn is_body_row(line: &str) -> bool {
    !js_trim(line).is_empty() && line.contains('|')
}

/// `findMarkdownTables`.
pub fn find_markdown_tables(text: &str) -> Vec<MarkdownTable> {
    let lines: Vec<&str> = text.split('\n').collect();
    let mut tables = Vec::new();
    let mut offset = 0;
    let mut fenced = false;
    let mut i = 0;
    while i < lines.len() {
        if fence_marker(lines[i]).is_some() {
            fenced = !fenced;
            offset += lines[i].len() + 1;
            i += 1;
            continue;
        }
        let align = lines.get(i + 1).and_then(|next| separator_row(next));
        match align {
            Some(align) if !fenced && lines[i].contains('|') => {
                let from = offset;
                let mut rows = vec![split_table_row(lines[i])];
                offset += lines[i].len() + lines[i + 1].len() + 2;
                i += 2;
                while i < lines.len() && is_body_row(lines[i]) {
                    rows.push(split_table_row(lines[i]));
                    offset += lines[i].len() + 1;
                    i += 1;
                }
                tables.push(MarkdownTable { from, to: text.len().min(offset - 1), rows, align });
            }
            _ => {
                offset += lines[i].len() + 1;
                i += 1;
            }
        }
    }
    tables
}

/// `serializeTable`: `| a | b |` rows under a `| --- | :---: |` separator, a line break inside a
/// cell written as `<br>`.
pub fn serialize_table(table: &MarkdownTable) -> String {
    let width = table.width();
    let row = |cells: &mut dyn Iterator<Item = String>| -> String {
        let cells: Vec<String> = cells.collect();
        format!("| {} |", cells.join(" | "))
    };
    let cell = |cells: &[String], i: usize| -> String {
        cells.get(i).map(|text| text.replace("\r\n", "<br>").replace('\n', "<br>")).unwrap_or_default()
    };
    let mut lines = Vec::with_capacity(table.rows.len() + 1);
    let header = table.rows.first().map(Vec::as_slice).unwrap_or_default();
    lines.push(row(&mut (0..width).map(|i| cell(header, i))));
    lines.push(row(
        &mut (0..width).map(|i| table.align.get(i).copied().unwrap_or_default().separator().to_owned())
    ));
    for cells in table.rows.iter().skip(1) {
        lines.push(row(&mut (0..width).map(|i| cell(cells, i))));
    }
    lines.join("\n")
}

/// The table with every column padded to its widest cell (vim-table-mode, v2 V5: a table is
/// source while the cursor is in it and aligned again when the cursor leaves it).
pub fn aligned_table(table: &MarkdownTable) -> String {
    use unicode_width::UnicodeWidthStr;
    let table = table.squared();
    let width = table.width();
    let text = |cell: &str| cell.replace("\r\n", "<br>").replace('\n', "<br>");
    let widths: Vec<usize> = (0..width)
        .map(|i| table.rows.iter().map(|row| text(&row[i]).width()).max().unwrap_or(0).max(3))
        .collect();
    let pad = |cell: &str, w: usize, align: Align| {
        let cell = text(cell);
        let room = w.saturating_sub(cell.width());
        match align {
            Align::Right => format!("{}{cell}", " ".repeat(room)),
            Align::Center => format!("{}{cell}{}", " ".repeat(room / 2), " ".repeat(room - room / 2)),
            Align::Left => format!("{cell}{}", " ".repeat(room)),
        }
    };
    let row = |cells: &[String]| {
        let cells: Vec<String> = (0..width).map(|i| pad(&cells[i], widths[i], table.align[i])).collect();
        format!("| {} |", cells.join(" | "))
    };
    let mut lines = Vec::with_capacity(table.rows.len() + 1);
    if let Some(header) = table.rows.first() {
        lines.push(row(header));
    }
    let rule: Vec<String> = (0..width)
        .map(|i| match table.align[i] {
            Align::Left => "-".repeat(widths[i]),
            Align::Center => format!(":{}:", "-".repeat(widths[i] - 2)),
            Align::Right => format!("{}:", "-".repeat(widths[i] - 1)),
        })
        .collect();
    lines.push(format!("| {} |", rule.join(" | ")));
    for cells in table.rows.iter().skip(1) {
        lines.push(row(cells));
    }
    lines.join("\n")
}

/// `escapePipes` of `editableTables.ts`: a `|` typed into a cell is written `\|`.
pub fn escape_pipes(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut previous = None;
    for c in text.chars() {
        if c == '|' && previous != Some('\\') {
            out.push('\\');
        }
        out.push(c);
        previous = Some(c);
    }
    out
}

#[cfg(test)]
mod tests {
    use serde_json::{Value, json};

    use super::*;

    fn golden() -> Value {
        serde_json::from_str(include_str!("../../../../../tui/golden/expected/tables.json")).expect("golden parses")
    }

    fn table_json(table: &MarkdownTable, text: &str) -> Value {
        json!({
            "source": &text[table.from..table.to],
            "rows": table.rows,
            "align": table.align.iter().map(|align| align.name()).collect::<Vec<_>>(),
            "serialized": serialize_table(table),
        })
    }

    #[test]
    fn rows_split_where_the_typescript_splits_them() {
        let golden = golden();
        let cases = golden["split"].as_array().expect("split");
        assert!(cases.len() >= 20);
        for case in cases {
            let row = case["row"].as_str().expect("row");
            assert_eq!(json!(split_table_row(row)), case["cells"], "{row:?}");
            assert_eq!(json!(escape_pipes(row)), case["escaped"], "{row:?}");
        }
    }

    #[test]
    fn tables_are_found_and_written_as_the_typescript_does() {
        let golden = golden();
        let cases = golden["find"].as_array().expect("find");
        assert!(cases.len() >= 12);
        for case in cases {
            let text = case["text"].as_str().expect("text");
            let found = find_markdown_tables(text);
            let ours: Vec<Value> = found.iter().map(|table| table_json(table, text)).collect();
            assert_eq!(json!(ours), case["tables"], "{text:?}");
        }
    }

    #[test]
    fn a_ragged_table_is_written_square() {
        let golden = golden();
        for case in golden["serialize"].as_array().expect("serialize") {
            let rows: Vec<Vec<String>> = serde_json::from_value(case["rows"].clone()).expect("rows");
            let align = case["align"]
                .as_array()
                .expect("align")
                .iter()
                .map(|name| match name.as_str() {
                    Some("center") => Align::Center,
                    Some("right") => Align::Right,
                    _ => Align::Left,
                })
                .collect();
            let table = MarkdownTable { from: 0, to: 0, rows, align };
            assert_eq!(json!(serialize_table(&table)), case["text"], "{case}");
            assert_eq!(json!(serialize_table(&table.squared())), case["text"], "{case}");
        }
    }

    #[test]
    fn an_empty_cell_keeps_a_place_for_the_caret() {
        assert_eq!(cell_ranges("|  | b |"), vec![2..2, 5..6]);
        assert_eq!(cell_ranges("||"), vec![1..1]);
        assert_eq!(cell_ranges("a|b"), vec![0..1, 2..3]);
        assert_eq!(cell_ranges("  | é | x |  "), vec![4..6, 9..10]);
    }
}
