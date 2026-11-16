//! Strict encodings (SPEC.md §1). base64 (keyset JSON) is RFC 4648 §4 with `=`
//! padding; base64url (envelopes) is §5 without padding. Decoders reject
//! characters outside the alphabet, wrong lengths and non-canonical encodings.
//! The `base64` crate's standard engines already require canonical trailing
//! bits and the right padding; the re-encode comparison is a second check.
use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use base64::Engine;

use crate::error::{fail, ErrorCode, Result};

pub fn to_base64(b: &[u8]) -> String {
    STANDARD.encode(b)
}

/// Strict RFC 4648 §4; a failure reports `code` (`bad_keyset` for keysets).
pub fn from_base64(s: &str, code: ErrorCode) -> Result<Vec<u8>> {
    if s.len() % 4 != 0 {
        return fail(code, "base64 length");
    }
    match STANDARD.decode(s) {
        Ok(b) if STANDARD.encode(&b) == s => Ok(b),
        _ => fail(code, "base64"),
    }
}

pub fn to_base64url(b: &[u8]) -> String {
    URL_SAFE_NO_PAD.encode(b)
}

/// Strict RFC 4648 §5 without padding; a failure reports `code` (`malformed` for envelopes).
pub fn from_base64url(s: &str, code: ErrorCode) -> Result<Vec<u8>> {
    if s.len() % 4 == 1 || s.contains('=') {
        return fail(code, "base64url length or padding");
    }
    match URL_SAFE_NO_PAD.decode(s) {
        Ok(b) if URL_SAFE_NO_PAD.encode(&b) == s => Ok(b),
        _ => fail(code, "base64url"),
    }
}

/// UTF-8 decode; invalid UTF-8 is `malformed`.
pub fn from_utf8(b: Vec<u8>) -> Result<String> {
    String::from_utf8(b).or_else(|_| fail(ErrorCode::Malformed, "plaintext is not valid UTF-8"))
}

/// Lower-case hex (the vectors' notation).
pub fn to_hex(b: &[u8]) -> String {
    const H: &[u8; 16] = b"0123456789abcdef";
    let mut s = String::with_capacity(b.len() * 2);
    for &x in b {
        s.push(H[(x >> 4) as usize] as char);
        s.push(H[(x & 15) as usize] as char);
    }
    s
}

pub fn from_hex(h: &str) -> Result<Vec<u8>> {
    fn nib(c: u8) -> Option<u8> {
        match c {
            b'0'..=b'9' => Some(c - b'0'),
            b'a'..=b'f' => Some(c - b'a' + 10),
            _ => None,
        }
    }
    let b = h.as_bytes();
    if b.len() % 2 != 0 {
        return fail(ErrorCode::Malformed, "bad hex");
    }
    b.chunks(2)
        .map(|p| match (nib(p[0]), nib(p[1])) {
            (Some(a), Some(c)) => Ok(a << 4 | c),
            _ => fail(ErrorCode::Malformed, "bad hex"),
        })
        .collect()
}

/// JSON string escaping exactly as JavaScript's `JSON.stringify` does it: `"`,
/// `\` and C0 controls escaped (`\b \f \n \r \t`, others `\u00xx`), everything
/// else (non-ASCII included) left as UTF-8. Used for file meta (SPEC.md §6.3).
pub fn json_quote(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\u{08}' => out.push_str("\\b"),
            '\u{0c}' => out.push_str("\\f"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}
