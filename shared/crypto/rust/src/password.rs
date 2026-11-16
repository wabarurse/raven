//! Password preparation (SPEC.md §2.1): trim White_Space (§1), then NFKD, then UTF-8.
use unicode_normalization::UnicodeNormalization;
use zeroize::Zeroizing;

use crate::error::{fail, ErrorCode, Result};

/// Unicode White_Space (UCD PropList.txt), exactly the SPEC.md §1 set. Not
/// U+FEFF, and not Rust's `char::is_whitespace` (which is the same set today,
/// but the spec pins the list so every port trims identically).
pub const WHITE_SPACE: [char; 25] = [
    '\u{09}', '\u{0a}', '\u{0b}', '\u{0c}', '\u{0d}', '\u{20}', '\u{85}', '\u{a0}', '\u{1680}', '\u{2000}',
    '\u{2001}', '\u{2002}', '\u{2003}', '\u{2004}', '\u{2005}', '\u{2006}', '\u{2007}', '\u{2008}',
    '\u{2009}', '\u{200a}', '\u{2028}', '\u{2029}', '\u{202f}', '\u{205f}', '\u{3000}',
];

pub fn is_white_space(c: char) -> bool {
    WHITE_SPACE.contains(&c)
}

pub fn trim_white_space(s: &str) -> &str {
    s.trim_matches(is_white_space)
}

/// Trim, NFKD, UTF-8. Empty → `bad_password`.
pub fn prepare_password(password: &str) -> Result<Zeroizing<Vec<u8>>> {
    let prepared: Zeroizing<String> = Zeroizing::new(trim_white_space(password).nfkd().collect());
    if prepared.is_empty() {
        return fail(ErrorCode::BadPassword, "empty password");
    }
    Ok(Zeroizing::new(prepared.as_bytes().to_vec()))
}
