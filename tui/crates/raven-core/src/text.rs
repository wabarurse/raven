//! Text measures the status bar shows, counted the way the desktop counts them.

/// JavaScript's `\s`: what `content.trim().split(/\s+/)` splits on.
pub fn is_js_space(c: char) -> bool {
    matches!(
        c,
        '\t' | '\n' | '\u{b}' | '\u{c}' | '\r' | ' ' | '\u{a0}' | '\u{1680}' | '\u{2000}'
            ..='\u{200a}' | '\u{2028}' | '\u{2029}' | '\u{202f}' | '\u{205f}' | '\u{3000}' | '\u{feff}'
    )
}

/// `content.trim().split(/\s+/).filter(Boolean).length` (`NoteScreen.svelte`).
pub fn word_count(text: &str) -> usize {
    text.split(is_js_space).filter(|word| !word.is_empty()).count()
}

/// `String.prototype.trim()`: JavaScript's white space, not Unicode's (`U+FEFF` goes, `U+0085` stays).
pub fn js_trim(text: &str) -> &str {
    text.trim_matches(is_js_space)
}

/// `content.length`: UTF-16 code units, which is what the desktop's "characters" shows.
pub fn utf16_len(text: &str) -> usize {
    text.chars().map(char::len_utf16).sum()
}

#[cfg(test)]
mod tests {
    use super::{utf16_len, word_count};

    #[test]
    fn counts_words_like_the_desktop() {
        assert_eq!(word_count(""), 0);
        assert_eq!(word_count("  \n\t "), 0);
        assert_eq!(word_count("one"), 1);
        assert_eq!(word_count("  one two\nthree\u{a0}four  "), 4);
        assert_eq!(word_count("# Title\n\n- [ ] task"), 6);
    }

    #[test]
    fn counts_characters_as_utf16_units() {
        assert_eq!(utf16_len("abc"), 3);
        assert_eq!(utf16_len("é"), 1);
        assert_eq!(utf16_len("😀"), 2);
        assert_eq!(utf16_len("a\nb"), 3);
    }
}
