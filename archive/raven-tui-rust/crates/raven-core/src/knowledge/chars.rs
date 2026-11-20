//! The character rules `knowledge.ts` leans on, spelled out: what JavaScript's regular
//! expressions and string methods mean by a space, a word character, a line, a lower-case
//! string, a position.

use std::borrow::Cow;
use std::cmp::Ordering;
use std::ops::Range;
use std::sync::LazyLock;

use icu_collator::CollatorBorrowed;
use icu_collator::options::CollatorOptions;
use icu_normalizer::ComposingNormalizerBorrowed;
use icu_properties::CodePointMapData;
use icu_properties::props::{GeneralCategory, GeneralCategoryGroup};

use crate::text::{is_js_space, js_trim, utf16_len};

/// What `.` refuses and what `^` / `$` treat as a line break under the `m` flag.
pub(super) fn is_line_terminator(c: char) -> bool {
    matches!(c, '\n' | '\r' | '\u{2028}' | '\u{2029}')
}

/// `\w` without the `u` flag: ASCII only.
pub(super) fn is_word_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

pub(super) fn is_word(c: char) -> bool {
    c.is_ascii() && is_word_byte(c as u8)
}

/// `[\p{L}\p{N}_/-]`: what a `#tag` is made of.
pub(super) fn is_tag_char(c: char) -> bool {
    if c.is_ascii() {
        return c.is_ascii_alphanumeric() || matches!(c, '_' | '/' | '-');
    }
    const LETTER_OR_NUMBER: GeneralCategoryGroup =
        GeneralCategoryGroup::Letter.union(GeneralCategoryGroup::Number);
    LETTER_OR_NUMBER.contains(CodePointMapData::<GeneralCategory>::new().get(c))
}

/// The character before `at`, and where it starts.
pub(super) fn char_before(text: &str, at: usize) -> Option<(char, usize)> {
    let c = text[..at].chars().next_back()?;
    Some((c, at - c.len_utf8()))
}

pub(super) fn char_at(text: &str, at: usize) -> Option<char> {
    text[at..].chars().next()
}

/// `text.trim().normalize('NFC').toLocaleLowerCase()`: how titles, aliases, tags, headings and
/// queries are compared.
pub fn normalize(text: &str) -> String {
    let text = js_trim(text);
    if text.is_ascii() {
        return text.to_ascii_lowercase();
    }
    const NFC: ComposingNormalizerBorrowed<'static> = ComposingNormalizerBorrowed::new_nfc();
    NFC.normalize(text).to_lowercase()
}

/// `text.trim().replace(/^(['"])(.*)\1$/, '$2')`: one pair of matching quotes comes off, unless
/// a line break sits between them.
pub(super) fn unquote(text: &str) -> &str {
    let text = js_trim(text);
    let bytes = text.as_bytes();
    if bytes.len() >= 2
        && matches!(bytes[0], b'\'' | b'"')
        && bytes[bytes.len() - 1] == bytes[0]
        && !text[1..text.len() - 1].contains(is_line_terminator)
    {
        &text[1..text.len() - 1]
    } else {
        text
    }
}

static COLLATOR: LazyLock<CollatorBorrowed<'static>> = LazyLock::new(|| {
    CollatorBorrowed::try_new(Default::default(), CollatorOptions::default())
        .expect("the root collation is compiled in")
});

/// `a.localeCompare(b)` in the desktop's locale: the order search results fall back to, and the
/// order any title list sorted "by name" must use to match the desktop.
pub fn compare_titles(a: &str, b: &str) -> Ordering {
    COLLATOR.compare(a, b)
}

/// Bytes that order the way [`compare_titles`] orders the titles they were made from, so a list
/// can be sorted without walking the collation tables for every comparison.
pub fn title_sort_key(title: &str) -> Box<[u8]> {
    let mut key = Vec::with_capacity(title.len() * 2 + 4);
    match COLLATOR.write_sort_key_to(title, &mut key) {
        Ok(_) => key.into_boxed_slice(),
        Err(never) => match never {},
    }
}

/// A position in JavaScript's units (UTF-16) → the byte it falls on. Past the end is the end; a
/// position inside a surrogate pair is the start of that character, with `true`.
pub(super) fn byte_of_unit(text: &str, unit: usize) -> (usize, bool) {
    if text.is_ascii() {
        return (unit.min(text.len()), false);
    }
    let mut units = 0;
    for (byte, c) in text.char_indices() {
        if units >= unit {
            return (byte, false);
        }
        units += c.len_utf16();
        if units > unit {
            return (byte, true);
        }
    }
    (text.len(), false)
}

/// A byte position → JavaScript's units.
pub fn unit_of_byte(text: &str, byte: usize) -> usize {
    let head = &text[..byte];
    if head.is_ascii() { byte } else { utf16_len(head) }
}

/// `text.slice(from, to)` in JavaScript's units. Half of a surrogate pair cannot exist in a Rust
/// string; where JavaScript would keep one, U+FFFD stands in, so every length that follows
/// still counts what JavaScript counts.
pub(super) fn slice_units(text: &str, from: usize, to: usize) -> Cow<'_, str> {
    if to <= from {
        return Cow::Borrowed("");
    }
    let (mut start, start_split) = byte_of_unit(text, from);
    let (end, end_split) = byte_of_unit(text, to);
    if !start_split && !end_split {
        return Cow::Borrowed(&text[start..end]);
    }
    let mut out = String::with_capacity(end.saturating_sub(start) + 6);
    if start_split {
        out.push('\u{fffd}');
        start += char_at(text, start).map_or(0, char::len_utf8);
    }
    // `to` is past `from`, so it is at least the unit after the pair `from` split.
    out.push_str(&text[start..end]);
    if end_split {
        out.push('\u{fffd}');
    }
    Cow::Owned(out)
}

/// `text.lastIndexOf(needle, from)` for an ASCII needle, in and out in JavaScript's units.
pub(super) fn last_index_of(text: &str, needle: u8, from: usize) -> Option<usize> {
    let (byte, _) = byte_of_unit(text, from);
    let end = (byte + 1).min(text.len());
    memchr::memrchr(needle, &text.as_bytes()[..end]).map(|at| unit_of_byte(text, at))
}

/// `encodeURI`: everything but letters, digits and `;,/?:@&=+$-_.!~*'()#` becomes `%XX` of its
/// UTF-8 bytes.
pub(super) fn encode_uri(text: &str) -> String {
    const HEX: &[u8; 16] = b"0123456789ABCDEF";
    let mut out = String::with_capacity(text.len());
    for &b in text.as_bytes() {
        if b.is_ascii_alphanumeric() || b";,/?:@&=+$-_.!~*'()#".contains(&b) {
            out.push(char::from(b));
        } else {
            out.push('%');
            out.push(char::from(HEX[usize::from(b >> 4)]));
            out.push(char::from(HEX[usize::from(b & 15)]));
        }
    }
    out
}

/// What `String.prototype.replace` makes of its replacement text when the pattern has no
/// groups: `$$` is a dollar, `$&` the match, `` $` `` what precedes it, `$'` what follows.
pub(super) fn expand_replacement(replacement: &str, text: &str, found: Range<usize>) -> String {
    if !replacement.contains('$') {
        return replacement.to_owned();
    }
    let mut out = String::with_capacity(replacement.len());
    let mut rest = replacement;
    while let Some(at) = rest.find('$') {
        out.push_str(&rest[..at]);
        let (insert, used) = match rest.as_bytes().get(at + 1) {
            Some(b'$') => ("$", 2),
            Some(b'&') => (&text[found.clone()], 2),
            Some(b'`') => (&text[..found.start], 2),
            Some(b'\'') => (&text[found.end..], 2),
            _ => ("$", 1),
        };
        out.push_str(insert);
        rest = &rest[at + used..];
    }
    out.push_str(rest);
    out
}

/// `text.replace(found, replacement)` once the match is known: the replacement expanded.
pub(super) fn replace_range(text: &str, found: Range<usize>, replacement: &str) -> String {
    let mut out = String::with_capacity(text.len() + replacement.len());
    out.push_str(&text[..found.start]);
    out.push_str(&expand_replacement(replacement, text, found.clone()));
    out.push_str(&text[found.end..]);
    out
}

/// How many bytes of JavaScript white space `text` starts with.
pub(super) fn space_run(text: &str) -> usize {
    text.len() - text.trim_start_matches(is_js_space).len()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn positions_convert_both_ways() {
        let text = "aé😀b";
        assert_eq!(byte_of_unit(text, 0), (0, false));
        assert_eq!(byte_of_unit(text, 2), (3, false));
        assert_eq!(byte_of_unit(text, 3), (3, true));
        assert_eq!(byte_of_unit(text, 4), (7, false));
        assert_eq!(byte_of_unit(text, 99), (8, false));
        assert_eq!(unit_of_byte(text, 7), 4);
        assert_eq!(last_index_of(text, b'b', 99), Some(4));
        assert_eq!(last_index_of(text, b'b', 3), None);
        assert_eq!(last_index_of(text, b'a', 0), Some(0));
        assert_eq!(last_index_of("", b'a', 0), None);
    }

    #[test]
    fn a_slice_through_a_surrogate_pair_keeps_its_length() {
        let text = "a😀b";
        assert_eq!(slice_units(text, 0, 4), "a😀b");
        assert_eq!(slice_units(text, 0, 2), "a\u{fffd}");
        assert_eq!(slice_units(text, 2, 4), "\u{fffd}b");
        assert_eq!(slice_units(text, 2, 3), "\u{fffd}");
        assert_eq!(slice_units(text, 1, 3), "😀");
        assert_eq!(slice_units(text, 2, 2), "");
        assert_eq!(slice_units(text, 3, 9), "b");
    }

    #[test]
    fn replacement_text_expands_like_javascript() {
        assert_eq!(replace_range("[[a]]", 2..3, "b"), "[[b]]");
        assert_eq!(replace_range("[[a]]", 2..3, "$$x$&y$`z$'$1$"), "[[$xay[[z]]$1$]]");
        assert_eq!(replace_range("aa", 0..0, "b"), "baa");
    }

    #[test]
    fn encode_uri_keeps_the_reserved_set() {
        assert_eq!(encode_uri("a b#c/é?x=1&y[]"), "a%20b#c/%C3%A9?x=1&y%5B%5D");
    }
}
