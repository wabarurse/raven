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
    /// For a list item: how many lists it sits in (1 for a top-level item). 0 otherwise.
    pub depth: u8,
    /// Whitespace-separated words on the line; the status bar's count is their sum.
    pub words: u32,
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
    let words = count_words(text);
    let (indent, rest) = split_indent(text);
    let record = |kind, carry| LineRecord { kind, carry, depth: 0, words };
    if before.fence.is_open() {
        let closes = indent <= 3
            && fence_run(rest).is_some_and(|(marker, len)| {
                marker == before.fence.marker
                    && len >= before.fence.len as usize
                    && rest[len..].trim().is_empty()
            });
        let carry = Carry { blank: false, ..before };
        return if closes {
            record(LineKind::FenceClose, Carry { fence: Fence::NONE, ..carry })
        } else {
            record(LineKind::FenceBody, carry)
        };
    }
    if rest.is_empty() {
        return record(LineKind::Blank, Carry { blank: true, ..before });
    }
    // An odd number of `%%` on the line opens a comment or closes the open one.
    let comment = before.comment ^ (text.matches("%%").count() % 2 == 1);
    let mut lists = before.lists;
    let carry = |lists| Carry { fence: Fence::NONE, lists, comment, blank: false };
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
        let kind = if (1..=6).contains(&hashes) && matches!(rest.as_bytes().get(hashes), None | Some(b' ' | b'\t'))
        {
            Some(LineKind::Heading(hashes as u8))
        } else if is_rule(rest) {
            Some(LineKind::Rule)
        } else if rest.starts_with('>') {
            Some(LineKind::Quote)
        } else {
            None
        };
        if let Some(kind) = kind {
            lists.close_to(indent);
            return record(kind, carry(lists));
        }
    }
    if let Some((ordered, body)) = after_list_marker(rest) {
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
        return LineRecord { kind, carry: carry(lists), depth, words };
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
        assert_eq!(depths("- a\n# heading\n  - b"), [1, 0, 1]);
    }

    #[test]
    fn a_comment_stays_open_across_lines_until_it_is_closed() {
        let open = |doc: &str| records(doc).into_iter().map(|record| record.carry.comment).collect::<Vec<_>>();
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
