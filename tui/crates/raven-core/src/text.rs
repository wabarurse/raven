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

/// `text.replace(/\s+/g, ' ')`: every run of JavaScript white space becomes one space.
pub fn collapse_js_space(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut in_space = false;
    for c in text.chars() {
        if is_js_space(c) {
            if !in_space {
                out.push(' ');
            }
            in_space = true;
        } else {
            out.push(c);
            in_space = false;
        }
    }
    out
}

/// `decodeURIComponent`: every `%XX` run must spell valid UTF-8, or the whole call fails
/// (JavaScript throws `URIError`) and the answer is `None`.
pub fn decode_uri_component(text: &str) -> Option<String> {
    if !text.contains('%') {
        return Some(text.to_string());
    }
    let bytes = text.as_bytes();
    let hex = |at: usize| -> Option<u8> {
        let digit = |b: u8| char::from(b).to_digit(16);
        (bytes.get(at) == Some(&b'%')).then_some(())?;
        Some((digit(*bytes.get(at + 1)?)? * 16 + digit(*bytes.get(at + 2)?)?) as u8)
    };
    let mut out = Vec::with_capacity(bytes.len());
    let mut at = 0;
    while at < bytes.len() {
        if bytes[at] != b'%' {
            out.push(bytes[at]);
            at += 1;
            continue;
        }
        let lead = hex(at)?;
        let length = match lead {
            0x00..=0x7f => 1,
            0xc0..=0xdf => 2,
            0xe0..=0xef => 3,
            0xf0..=0xf7 => 4,
            _ => return None,
        };
        let mut sequence = [lead, 0, 0, 0];
        for (k, slot) in sequence.iter_mut().enumerate().take(length).skip(1) {
            *slot = hex(at + 3 * k)?;
        }
        // Rejects what JavaScript rejects: stray continuation bytes, overlong forms, surrogates.
        std::str::from_utf8(&sequence[..length]).ok()?;
        out.extend_from_slice(&sequence[..length]);
        at += 3 * length;
    }
    String::from_utf8(out).ok()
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
