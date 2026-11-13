//! The block scanner: one small record per line (plan §4, design 2).
//!
//! A record is the line's kind plus the fence state after it, so an edit only has to rescan from
//! the changed line until a record comes out equal to the cached one. Source mode uses the kind to
//! colour a line; live preview (P4) builds its rendering on the same records.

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

/// The cached scan of one line.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub struct LineRecord {
    pub kind: LineKind,
    pub fence_after: Fence,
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

/// Scan one line (without its line break) given the fence state before it.
pub fn scan_line(text: &str, fence_before: Fence) -> LineRecord {
    let words = count_words(text);
    let (indent, rest) = split_indent(text);
    if fence_before.is_open() {
        let closes = indent <= 3
            && fence_run(rest).is_some_and(|(marker, len)| {
                marker == fence_before.marker
                    && len >= fence_before.len as usize
                    && rest[len..].trim().is_empty()
            });
        return if closes {
            LineRecord { kind: LineKind::FenceClose, fence_after: Fence::NONE, words }
        } else {
            LineRecord { kind: LineKind::FenceBody, fence_after: fence_before, words }
        };
    }
    let plain = |kind| LineRecord { kind, fence_after: Fence::NONE, words };
    if rest.is_empty() {
        return plain(LineKind::Blank);
    }
    if indent <= 3
        && let Some((marker, len)) = fence_run(rest)
        && (marker != b'`' || !rest[len..].contains('`'))
    {
        let fence_after = Fence { marker, len: len.min(255) as u8 };
        return LineRecord { kind: LineKind::FenceOpen, fence_after, words };
    }
    if indent <= 3 {
        let hashes = rest.bytes().take_while(|&b| b == b'#').count();
        if (1..=6).contains(&hashes) && matches!(rest.as_bytes().get(hashes), None | Some(b' ' | b'\t')) {
            return plain(LineKind::Heading(hashes as u8));
        }
        if is_rule(rest) {
            return plain(LineKind::Rule);
        }
        if rest.starts_with('>') {
            return plain(LineKind::Quote);
        }
    }
    if let Some((ordered, body)) = after_list_marker(rest) {
        let indent = indent.min(255) as u8;
        let bytes = body.as_bytes();
        let boxed = bytes.len() >= 3
            && bytes[0] == b'['
            && bytes[2] == b']'
            && matches!(bytes[1], b' ' | b'x' | b'X')
            && matches!(bytes.get(3), None | Some(b' ' | b'\t'));
        return plain(if boxed {
            LineKind::Task { indent, checked: bytes[1] != b' ' }
        } else {
            LineKind::ListItem { indent, ordered }
        });
    }
    if is_embed(rest) {
        return plain(LineKind::Embed);
    }
    if rest.starts_with('|') {
        return plain(LineKind::TableRow);
    }
    plain(LineKind::Paragraph)
}

/// `LIST_LINE` of `shared/notesEngine/src/listIndentExtension.ts`: a list marker followed by
/// whitespace or the end of the line. `---` and `-5` are deliberately not list lines.
pub fn is_list_line(text: &str) -> bool {
    after_list_marker(text.trim_start_matches(is_js_space)).is_some()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn kinds(doc: &str) -> Vec<LineKind> {
        let mut fence = Fence::NONE;
        doc.split('\n')
            .map(|line| {
                let record = scan_line(line, fence);
                fence = record.fence_after;
                record.kind
            })
            .collect()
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
        assert_eq!(scan_line("- [ ] buy  milk", Fence::NONE).words, 5);
        assert_eq!(scan_line("", Fence::NONE).words, 0);
        assert_eq!(scan_line("```", Fence { marker: b'`', len: 3 }).words, 1);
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
