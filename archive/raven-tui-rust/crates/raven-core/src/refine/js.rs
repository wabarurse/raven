//! The corners of JavaScript the refine port has to reproduce to stay byte-identical with
//! `shared/notesEngine/src/refine.ts`: what `\s` and `trim()` call whitespace, what `.` and `\d`
//! match without the `u` flag, and `length` counted in UTF-16 units.

use std::sync::LazyLock;

/// ECMAScript `WhiteSpace` + `LineTerminator`: what `\s` matches and `trim()` removes. Rust's
/// `char::is_whitespace` differs by two characters (it has U+0085, it lacks U+FEFF).
pub(crate) fn is_space(c: char) -> bool {
    matches!(
        c,
        '\t' | '\n' | '\u{b}' | '\u{c}' | '\r' | ' ' | '\u{a0}' | '\u{1680}' | '\u{2000}'
            ..='\u{200a}' | '\u{2028}' | '\u{2029}' | '\u{202f}' | '\u{205f}' | '\u{3000}' | '\u{feff}'
    )
}

/// The same set, written as the inside of a character class.
const SPACE_CLASS: &str =
    "\\t\\n\u{b}\u{c}\\r \u{a0}\u{1680}\u{2000}-\u{200a}\u{2028}\u{2029}\u{202f}\u{205f}\u{3000}\u{feff}";

/// `String.prototype.trim`.
pub(crate) fn trim(text: &str) -> &str {
    text.trim_matches(is_space)
}

pub(crate) fn trim_end(text: &str) -> &str {
    text.trim_end_matches(is_space)
}

/// `!text.trim()`.
pub(crate) fn is_blank(text: &str) -> bool {
    text.chars().all(is_space)
}

/// `String.prototype.length`: UTF-16 code units.
pub(crate) fn len16(text: &str) -> usize {
    text.chars().map(char::len_utf16).sum()
}

/// A line terminator, for `^` under the `m` flag and for `.`.
pub(crate) fn is_line_end(c: char) -> bool {
    matches!(c, '\n' | '\r' | '\u{2028}' | '\u{2029}')
}

/// Rewrites a pattern written the JavaScript way into one the `regex` crates read the same
/// way: `\s` is the ECMAScript set, `\d` is ASCII, `.` stops at every line terminator.
/// Everything else is passed through, so a pattern here reads like its original.
pub(crate) fn pattern(source: &str) -> String {
    let mut out = String::with_capacity(source.len() + 64);
    let mut in_class = false;
    let mut chars = source.chars();
    while let Some(c) = chars.next() {
        match c {
            '\\' => match chars.next() {
                Some('s') if in_class => out.push_str(SPACE_CLASS),
                Some('s') => {
                    out.push('[');
                    out.push_str(SPACE_CLASS);
                    out.push(']');
                }
                Some('d') if in_class => out.push_str("0-9"),
                Some('d') => out.push_str("[0-9]"),
                Some(other) => {
                    out.push('\\');
                    out.push(other);
                }
                None => out.push('\\'),
            },
            '[' if !in_class => {
                in_class = true;
                out.push('[');
            }
            ']' if in_class => {
                in_class = false;
                out.push(']');
            }
            '.' if !in_class => out.push_str("[^\\n\\r\u{2028}\u{2029}]"),
            other => out.push(other),
        }
    }
    out
}

/// A pattern without look-around or back-references: the linear-time engine.
pub(crate) fn regex(source: &str) -> regex::Regex {
    regex::Regex::new(&pattern(source)).unwrap_or_else(|error| panic!("{source}: {error}"))
}

/// A pattern that needs look-around or a back-reference.
pub(crate) fn fancy(source: &str) -> fancy_regex::Regex {
    fancy_regex::Regex::new(&pattern(source)).unwrap_or_else(|error| panic!("{source}: {error}"))
}

/// A compiled pattern, built on first use.
pub(crate) type Lazy<T> = LazyLock<T>;

macro_rules! re {
    ($name:ident, $source:expr) => {
        static $name: $crate::refine::js::Lazy<regex::Regex> =
            $crate::refine::js::Lazy::new(|| $crate::refine::js::regex($source));
    };
}

macro_rules! fancy_re {
    ($name:ident, $source:expr) => {
        static $name: $crate::refine::js::Lazy<fancy_regex::Regex> =
            $crate::refine::js::Lazy::new(|| $crate::refine::js::fancy($source));
    };
}

pub(crate) use {fancy_re, re};

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn whitespace_is_javascripts_not_rusts() {
        assert!(is_space('\u{feff}') && !'\u{feff}'.is_whitespace());
        assert!(!is_space('\u{85}') && '\u{85}'.is_whitespace());
        assert_eq!(trim("\u{feff} a\u{a0}\n"), "a");
        assert_eq!(trim("\u{85}a"), "\u{85}a");
        assert!(regex(r"^\s$").is_match("\u{feff}"));
        assert!(!regex(r"^\s$").is_match("\u{85}"));
        assert!(regex(r"^[^\s#]$").is_match("\u{85}"));
    }

    #[test]
    fn digits_are_ascii_and_a_dot_stops_at_every_line_terminator() {
        assert!(regex(r"^\d+$").is_match("2026"));
        assert!(!regex(r"^\d+$").is_match("٣"));
        assert_eq!(regex("^.*").find("a\u{2028}b").map(|m| m.as_str()), Some("a"));
        assert_eq!(regex(r"^[.]").find(".").map(|m| m.as_str()), Some("."));
        assert_eq!(regex(r"^\.").find("a"), None);
    }

    #[test]
    fn length_is_counted_in_utf16_units() {
        assert_eq!(len16("añ"), 2);
        assert_eq!(len16("😀"), 2);
    }
}
