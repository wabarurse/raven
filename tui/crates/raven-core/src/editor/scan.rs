//! The block scanner: one small record per line (plan §4, design 2).
//!
//! A record is the line's kind plus what the line hands to the next one (the open fence, the
//! lists it sits in, an open `%%` comment), so an edit only has to rescan from the changed line
//! until a record comes out equal to the cached one. Live preview builds its rendering on these
//! records; nothing else in the editor looks further than one line.

use crate::text::is_js_space;

/// What a line is, decided from the line and the fence state before it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum LineKind {
    #[default]
    Blank,
    Paragraph,
    /// `#` … `######`, with the level.
    Heading(u8),
    /// `- `, `* `, `+ `, `1. `, `1) `; `indent` in columns.
    ListItem {
        indent: u8,
        ordered: bool,
    },
    /// A list item that starts with `[ ]` or `[x]`.
    Task {
        indent: u8,
        checked: bool,
    },
    Quote,
    FenceOpen,
    FenceBody,
    FenceClose,
    /// A line that starts with `|`. Whether it belongs to a real table needs its neighbours (P4).
    TableRow,
    Rule,
    /// A line holding only `![[…]]` or `![…](…)`.
    Embed,
}

/// The open code fence, if any: its marker character and length.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub struct Fence {
    marker: u8,
    len: u8,
}

impl Fence {
    pub const NONE: Fence = Fence { marker: 0, len: 0 };

    pub fn is_open(self) -> bool {
        self.marker != 0
    }
}

/// Lists nest this deep before the scanner stops telling the levels apart.
const MAX_LISTS: usize = 12;

/// The list items a line sits inside, outermost first: the column where each item's text starts.
/// A later line belongs to an item when it is indented at least that far (CommonMark's rule,
/// which is also how the desktop's syntax tree nests them).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub struct ListStack {
    cols: [u8; MAX_LISTS],
    len: u8,
}

impl ListStack {
    pub fn depth(self) -> usize {
        usize::from(self.len)
    }

    /// The column where the text of the item at `level` (0 for the outermost) starts.
    pub fn col(self, level: usize) -> Option<usize> {
        (level < self.depth()).then(|| usize::from(self.cols[level]))
    }

    fn innermost(self) -> usize {
        self.depth().checked_sub(1).and_then(|level| self.col(level)).unwrap_or(0)
    }

    /// Closes every item whose text starts right of `indent`.
    fn close_to(&mut self, indent: usize) {
        while self.len > 0 && indent < usize::from(self.cols[usize::from(self.len) - 1]) {
            self.len -= 1;
        }
    }

    fn open(&mut self, content_col: usize) {
        let col = content_col.min(255) as u8;
        if usize::from(self.len) == MAX_LISTS {
            self.cols[MAX_LISTS - 1] = col;
        } else {
            self.cols[usize::from(self.len)] = col;
            self.len += 1;
        }
    }
}

/// What a line hands to the one after it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub struct Carry {
    pub fence: Fence,
    pub lists: ListStack,
    /// The same, for the lists inside the quote the line belongs to (empty outside a quote).
    pub quoted: ListStack,
    /// A `%%` comment is still open at the line break.
    pub comment: bool,
    /// The line was blank, so a paragraph after it starts afresh instead of continuing an item.
    pub blank: bool,
}

/// The cached scan of one line.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub struct LineRecord {
    pub kind: LineKind,
    /// The state after this line.
    pub carry: Carry,
    /// For a list item: how many lists it sits in (1 for a top-level item). For a quote: the
    /// same for a list item inside it. 0 otherwise.
    pub depth: u8,
    /// Whitespace-separated words on the line; the status bar's count is their sum.
    pub words: u32,
    /// What the line could be in a table (E14): [`HAS_PIPE`], [`IS_SEPARATOR`]. Never set inside
    /// a code block.
    pub table: u8,
}

/// The line holds a `|`: it can be a table's header or one of its body lines.
pub const HAS_PIPE: u8 = 1;
/// The line is a table's `| --- | :---: |` line when the line above it holds a `|`.
pub const IS_SEPARATOR: u8 = 2;

fn table_flags(text: &str) -> u8 {
    let mut flags = 0;
    if text.contains('|') {
        flags |= HAS_PIPE;
    }
    // Only dashes, colons, pipes and blanks can make a separator; most lines stop at their first byte.
    if text.bytes().all(|b| matches!(b, b'-' | b':' | b'|' | b' ' | b'\t'))
        && text.contains("---")
        && crate::tables::separator_row(text).is_some()
    {
        flags |= IS_SEPARATOR;
    }
    flags
}

fn count_words(text: &str) -> u32 {
    text.split(is_js_space).filter(|word| !word.is_empty()).count() as u32
}

/// Leading indentation in columns (a tab counts as four), and the rest of the line.
fn split_indent(text: &str) -> (usize, &str) {
    let mut cols = 0;
    for (index, c) in text.char_indices() {
        match c {
            ' ' => cols += 1,
            '\t' => cols += 4 - cols % 4,
            _ => return (cols, &text[index..]),
        }
    }
    (cols, "")
}

/// A run of at least three of the same fence character at the start of `rest`.
fn fence_run(rest: &str) -> Option<(u8, usize)> {
    let marker = *rest.as_bytes().first()?;
    if marker != b'`' && marker != b'~' {
        return None;
    }
    let len = rest.bytes().take_while(|&b| b == marker).count();
    (len >= 3).then_some((marker, len))
}

fn is_rule(rest: &str) -> bool {
    let mut marker = None;
    let mut count = 0;
    for c in rest.chars() {
        match c {
            ' ' | '\t' => {}
            '-' | '*' | '_' if marker.is_none_or(|m| m == c) => {
                marker = Some(c);
                count += 1;
            }
            _ => return false,
        }
    }
    count >= 3
}

/// The text after a list marker, when `rest` starts with one (`- `, `* `, `+ `, `12. `, `3) `).
fn after_list_marker(rest: &str) -> Option<(bool, &str)> {
    let bytes = rest.as_bytes();
    let (ordered, marker_len) = match bytes.first()? {
        b'-' | b'+' | b'*' => (false, 1),
        b'0'..=b'9' => {
            let digits = bytes.iter().take_while(|b| b.is_ascii_digit()).count();
            if digits > 9 || !matches!(bytes.get(digits), Some(b'.' | b')')) {
                return None;
            }
            (true, digits + 1)
        }
        _ => return None,
    };
    match bytes.get(marker_len) {
        None => Some((ordered, "")),
        Some(b' ' | b'\t') => Some((ordered, &rest[marker_len + 1..])),
        _ => None,
    }
}

fn is_embed(rest: &str) -> bool {
    let rest = rest.trim_end();
    if let Some(inner) = rest.strip_prefix("![[").and_then(|r| r.strip_suffix("]]")) {
        return !inner.is_empty() && !inner.contains("]]");
    }
    if let Some(inner) = rest.strip_prefix("![").and_then(|r| r.strip_suffix(')')) {
        return inner.matches("](").count() == 1;
    }
    false
}

/// Bytes of a quote's markers at the start of `rest`: each `>` with the space after it.
pub(crate) fn quote_prefix(rest: &str) -> usize {
    let bytes = rest.as_bytes();
    let mut at = 0;
    let mut end = 0;
    while bytes.get(at) == Some(&b'>') {
        at += 1;
        if bytes.get(at) == Some(&b' ') {
            at += 1;
        }
        end = at;
        let gap = bytes[at..].iter().take(3).take_while(|&&b| b == b' ').count();
        if bytes.get(at + gap) == Some(&b'>') {
            at += gap;
        }
    }
    end
}

/// The column an item's text starts at, given the marker's indent and the text from the marker on.
fn content_col(indent: usize, rest: &str) -> usize {
    let marker = rest.bytes().take_while(|b| !matches!(b, b' ' | b'\t')).count();
    let spaces = rest[marker..].bytes().take_while(|&b| b == b' ').count();
    let blank = rest[marker..].trim().is_empty();
    // One to four spaces belong to the marker; more (or none, on an empty item) count as one.
    indent + marker + if blank || !(1..=4).contains(&spaces) { 1 } else { spaces }
}

/// Scan one line (without its line break) given what the line before handed down.
pub fn scan_line(text: &str, before: Carry) -> LineRecord {
    let mut record = scan_block(text, before);
    if !matches!(record.kind, LineKind::FenceOpen | LineKind::FenceBody | LineKind::FenceClose) {
        record.table = table_flags(text);
    }
    record
}

fn scan_block(text: &str, before: Carry) -> LineRecord {
    let words = count_words(text);
    let (indent, rest) = split_indent(text);
    let record = |kind, carry| LineRecord { kind, carry, depth: 0, words, table: 0 };
    if before.fence.is_open() {
        let closes = indent <= 3
            && fence_run(rest).is_some_and(|(marker, len)| {
                marker == before.fence.marker
                    && len >= before.fence.len as usize
                    && rest[len..].trim().is_empty()
            });
        let carry = Carry { blank: false, quoted: ListStack::default(), ..before };
        return if closes {
            record(LineKind::FenceClose, Carry { fence: Fence::NONE, ..carry })
        } else {
            record(LineKind::FenceBody, carry)
        };
    }
    if rest.is_empty() {
        return record(LineKind::Blank, Carry { blank: true, quoted: ListStack::default(), ..before });
    }
    // An odd number of `%%` on the line opens a comment or closes the open one.
    let comment = before.comment ^ (text.matches("%%").count() % 2 == 1);
    let mut lists = before.lists;
    let carry =
        |lists| Carry { fence: Fence::NONE, lists, quoted: ListStack::default(), comment, blank: false };
    if indent <= 3
        && let Some((marker, len)) = fence_run(rest)
        && (marker != b'`' || !rest[len..].contains('`'))
    {
        lists.close_to(indent);
        let fence = Fence { marker, len: len.min(255) as u8 };
        return record(LineKind::FenceOpen, Carry { fence, comment: before.comment, ..carry(lists) });
    }
    if indent <= 3 {
        let hashes = rest.bytes().take_while(|&b| b == b'#').count();
        let kind = if (1..=6).contains(&hashes)
            && matches!(rest.as_bytes().get(hashes), None | Some(b' ' | b'\t'))
        {
            Some(LineKind::Heading(hashes as u8))
        } else if is_rule(rest) {
            Some(LineKind::Rule)
        } else if rest.starts_with('>') {
            // What the quote holds is scanned for list items the same way, with a list stack
            // that lives as long as the quote does.
            lists.close_to(indent);
            let content = &rest[quote_prefix(rest)..];
            let (inner_indent, inner) = split_indent(content);
            let mut quoted = before.quoted;
            let mut depth = 0;
            let mut nearest = quoted;
            nearest.close_to(inner_indent);
            if inner_indent < nearest.innermost() + 4 && after_list_marker(inner).is_some() {
                quoted = nearest;
                quoted.open(content_col(inner_indent, inner));
                depth = quoted.depth() as u8;
            }
            return LineRecord {
                kind: LineKind::Quote,
                carry: Carry { quoted, ..carry(lists) },
                depth,
                words,
                table: 0,
            };
        } else {
            None
        };
        if let Some(kind) = kind {
            lists.close_to(indent);
            return record(kind, carry(lists));
        }
    }
    // Four columns or more past where a block may start is indented code or more of the
    // paragraph above, never a list item.
    let mut enclosing = before.lists;
    enclosing.close_to(indent);
    if indent < enclosing.innermost() + 4
        && let Some((ordered, body)) = after_list_marker(rest)
    {
        lists.close_to(indent);
        lists.open(content_col(indent, rest));
        let depth = lists.depth() as u8;
        let indent = indent.min(255) as u8;
        let bytes = body.as_bytes();
        let boxed = bytes.len() >= 3
            && bytes[0] == b'['
            && bytes[2] == b']'
            && matches!(bytes[1], b' ' | b'x' | b'X')
            && matches!(bytes.get(3), None | Some(b' ' | b'\t'));
        let kind = if boxed {
            LineKind::Task { indent, checked: bytes[1] != b' ' }
        } else {
            LineKind::ListItem { indent, ordered }
        };
        return LineRecord { kind, carry: carry(lists), depth, words, table: 0 };
    }
    // Text right after an item's own text continues it wherever it starts (a lazy continuation);
    // after a blank line it has to be indented under the item to stay inside.
    if before.blank {
        lists.close_to(indent);
    }
    let kind = if is_embed(rest) {
        LineKind::Embed
    } else if rest.starts_with('|') {
        LineKind::TableRow
    } else {
        LineKind::Paragraph
    };
    record(kind, carry(lists))
}

/// `LIST_LINE` of `shared/notesEngine/src/listIndentExtension.ts`: a list marker followed by
/// whitespace or the end of the line. `---` and `-5` are deliberately not list lines.
pub fn is_list_line(text: &str) -> bool {
    after_list_marker(text.trim_start_matches(is_js_space)).is_some()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn records(doc: &str) -> Vec<LineRecord> {
        let mut carry = Carry::default();
        doc.split('\n')
            .map(|line| {
                let record = scan_line(line, carry);
                carry = record.carry;
                record
            })
            .collect()
    }

    fn kinds(doc: &str) -> Vec<LineKind> {
        records(doc).into_iter().map(|record| record.kind).collect()
    }

    #[test]
    fn classifies_each_block_kind() {
        use LineKind::*;
        let doc = "# Title\n\nplain text\n### Third\n####### seven\n- item\n    * nested\n12. ordered\n- [ ] todo\n  - [x] done\n> quote\n---\n* * *\n| a | b |\n![[image.png]]\n![alt|240](http://x/y.png)\n#tag not heading\n-5 degrees";
        assert_eq!(
            kinds(doc),
            vec![
                Heading(1),
                Blank,
                Paragraph,
                Heading(3),
                Paragraph,
                ListItem { indent: 0, ordered: false },
                ListItem { indent: 4, ordered: false },
                ListItem { indent: 0, ordered: true },
                Task { indent: 0, checked: false },
                Task { indent: 2, checked: true },
                Quote,
                Rule,
                Rule,
                TableRow,
                Embed,
                Embed,
                Paragraph,
                Paragraph,
            ]
        );
    }

    #[test]
    fn fences_carry_state_and_close_only_on_a_matching_marker() {
        use LineKind::*;
        assert_eq!(
            kinds("```rust\n# not a heading\n~~~\n```\nafter"),
            vec![FenceOpen, FenceBody, FenceBody, FenceClose, Paragraph]
        );
        assert_eq!(
            kinds("~~~~\n```\n~~~\n~~~~~\nx"),
            vec![FenceOpen, FenceBody, FenceBody, FenceClose, Paragraph]
        );
        // An unclosed fence runs to the end; inline code with backticks does not open one.
        assert_eq!(kinds("```\na\nb"), vec![FenceOpen, FenceBody, FenceBody]);
        assert_eq!(kinds("``` a ` b"), vec![Paragraph]);
    }

    #[test]
    fn counts_words_per_line() {
        assert_eq!(scan_line("- [ ] buy  milk", Carry::default()).words, 5);
        assert_eq!(scan_line("", Carry::default()).words, 0);
        let in_fence = Carry { fence: Fence { marker: b'`', len: 3 }, ..Carry::default() };
        assert_eq!(scan_line("```", in_fence).words, 1);
    }

    #[test]
    fn list_depth_follows_the_item_text_column_not_the_indent_width() {
        let depths = |doc: &str| records(doc).into_iter().map(|record| record.depth).collect::<Vec<_>>();
        // Four-space and two-space nests count the same; a sibling returns to its own level.
        assert_eq!(depths("- a\n    - b\n        - c\n    - d\n- e"), [1, 2, 3, 2, 1]);
        assert_eq!(depths("- a\n  - b\n    - c\n- d"), [1, 2, 3, 1]);
        // A numbered list nests a bulleted one, and one space of indent is still a sibling.
        assert_eq!(depths("1. a\n   - b\n2. c\n - d"), [1, 2, 1, 1]);
        // A blank line keeps the list open; text at the margin after it closes it.
        assert_eq!(depths("- a\n\n  - b\n\ntext\n  - c"), [1, 0, 2, 0, 0, 1]);
        // Text straight after an item continues it, so the next nested item is still nested.
        assert_eq!(depths("- a\nlazy\n  - b"), [1, 0, 2]);
        // Indented four or more past the enclosing block is not an item at all.
        assert_eq!(depths("    - code\n- a\n      - text\n    - b"), [0, 1, 0, 2]);
        assert_eq!(depths("- a\n# heading\n  - b"), [1, 0, 1]);
    }

    #[test]
    fn lists_inside_a_quote_nest_on_their_own_stack() {
        let depths = |doc: &str| records(doc).into_iter().map(|record| record.depth).collect::<Vec<_>>();
        assert_eq!(depths("> - a\n>   - b\n> - c\n> text\n- d"), [1, 2, 1, 0, 1]);
        // The quote ending ends its lists; the list around the quote is untouched by it.
        assert_eq!(depths("> - a\n\n>   - b"), [1, 0, 1]);
        assert_eq!(depths("- a\n  - b\n> - q\n  - c"), [1, 2, 1, 1]);
    }

    #[test]
    fn a_comment_stays_open_across_lines_until_it_is_closed() {
        let open =
            |doc: &str| records(doc).into_iter().map(|record| record.carry.comment).collect::<Vec<_>>();
        assert_eq!(open("a %%b%% c\n%% start\nmiddle\nend %% x\ny"), [false, true, true, false, false]);
        // Inside a code fence `%%` is code.
        assert_eq!(open("```\n%%\n```\nx"), [false, false, false, false]);
    }

    #[test]
    fn list_line_matches_the_typescript_pattern() {
        for line in ["- a", "  * b", "+ c", "1. d", "23) e", "-", "\t- f"] {
            assert!(is_list_line(line), "{line:?}");
        }
        for line in ["---", "-5", "text", "", "1.5", "1234567890. x", "#- x"] {
            assert!(!is_list_line(line), "{line:?}");
        }
    }
}
