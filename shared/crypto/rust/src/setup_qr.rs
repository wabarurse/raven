//! The setup QR payload (SPEC.md §8, plan D9): server URL + API token + Secret Key, never the
//! password or a vault key.
//!
//! `raven-setup:v1?server=<pct>&token=<pct>&sk=<formatted Secret Key>`
use std::collections::HashMap;
use std::fmt;

use crate::error::{fail, ErrorCode, Result};
use crate::secret_key::{format_secret_key, parse_secret_key, SecretKey};

pub const SETUP_PREFIX: &str = "raven-setup:v1?";

#[derive(Clone)]
pub struct SetupPayload {
    pub server: String,
    pub token: String,
    pub secret_key: SecretKey,
}

impl fmt::Debug for SetupPayload {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SetupPayload")
            .field("server", &self.server)
            .field("token", &"[redacted]")
            .field("secret_key", &self.secret_key)
            .finish()
    }
}

/// Percent-encode every UTF-8 byte outside `A–Z a–z 0–9 - . _ ~`, upper-case hex.
pub fn pct_encode(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for &b in s.as_bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// `%XX` in either case → byte; `+` stays a literal plus; the bytes must be UTF-8.
fn pct_decode(s: &str) -> Result<String> {
    fn hex(c: u8) -> Option<u8> {
        (c as char).to_digit(16).map(|d| d as u8)
    }
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' {
            match (b.get(i + 1).copied().and_then(hex), b.get(i + 2).copied().and_then(hex)) {
                (Some(h), Some(l)) => out.push(h << 4 | l),
                _ => return fail(ErrorCode::Malformed, "bad percent-encoding"),
            }
            i += 3;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8(out).or_else(|_| fail(ErrorCode::Malformed, "percent-encoding is not UTF-8"))
}

fn is_loopback(host: &str) -> bool {
    if host == "localhost" || host == "[::1]" {
        return true;
    }
    let Some(rest) = host.strip_prefix("127.") else { return false };
    let parts: Vec<&str> = rest.split('.').collect();
    parts.len() == 3
        && parts.iter().all(|p| {
            (1..=3).contains(&p.len())
                && p.bytes().all(|c| c.is_ascii_digit())
                && p.parse::<u32>().is_ok_and(|n| n <= 255)
        })
}

/// §8 server rule: `https://` + host, or `http://` only for a loopback host; printable ASCII,
/// no user info, optional port. `code` is what a syntax problem reports (`malformed` when
/// parsing, `invalid_argument` when writing).
pub fn check_server_url(url: &str, code: ErrorCode) -> Result<()> {
    if url.is_empty() || !url.bytes().all(|b| (0x21..=0x7e).contains(&b)) {
        return fail(code, "server must be printable ASCII without spaces");
    }
    let (http, rest) = if let Some(r) = url.strip_prefix("https://") {
        (false, r)
    } else if let Some(r) = url.strip_prefix("http://") {
        (true, r)
    } else {
        return fail(code, "server must start with https:// or http://");
    };
    let authority = &rest[..rest.find(['/', '?', '#']).unwrap_or(rest.len())];
    if authority.contains('@') {
        return fail(code, "server must not carry user info");
    }
    // host = "[" (hex | ":" | ".")+ "]"  |  [^:\[\]]+ ; then optional ":" 1–5 digits.
    let (host, port) = if authority.starts_with('[') {
        let Some(close) = authority.find(']') else { return fail(code, "server host") };
        let inner = &authority[1..close];
        if inner.is_empty() || !inner.bytes().all(|c| c.is_ascii_hexdigit() || c == b':' || c == b'.') {
            return fail(code, "server host");
        }
        (&authority[..=close], &authority[close + 1..])
    } else {
        let end = authority.find([':', '[', ']']).unwrap_or(authority.len());
        if end == 0 {
            return fail(code, "server host");
        }
        (&authority[..end], &authority[end..])
    };
    if !port.is_empty() {
        let digits = port.strip_prefix(':').unwrap_or("");
        if !(1..=5).contains(&digits.len()) || !digits.bytes().all(|c| c.is_ascii_digit()) {
            return fail(code, "server host");
        }
    }
    if http && !is_loopback(&host.to_ascii_lowercase()) {
        return fail(ErrorCode::InsecureServer, "http:// is only allowed for a loopback server");
    }
    Ok(())
}

pub fn format_setup_qr(p: &SetupPayload) -> Result<String> {
    check_server_url(&p.server, ErrorCode::InvalidArgument)?;
    Ok(format!(
        "{SETUP_PREFIX}server={}&token={}&sk={}",
        pct_encode(&p.server),
        pct_encode(&p.token),
        format_secret_key(&p.secret_key)
    ))
}

/// `raven-setup:v<digits>?` with a version other than `v1`.
fn other_version(input: &str) -> bool {
    let Some(rest) = input.strip_prefix("raven-setup:v") else { return false };
    let digits = rest.bytes().take_while(u8::is_ascii_digit).count();
    digits > 0 && rest.as_bytes().get(digits) == Some(&b'?')
}

/// Parse a scanned setup code (§8). Unknown fields are ignored; duplicates and missing fields
/// are `malformed`.
pub fn parse_setup_qr(input: &str) -> Result<SetupPayload> {
    let Some(query) = input.strip_prefix(SETUP_PREFIX) else {
        if other_version(input) {
            return fail(ErrorCode::UnsupportedVersion, "setup QR version");
        }
        return fail(ErrorCode::Malformed, "not a raven setup code");
    };
    let mut fields: HashMap<&str, String> = HashMap::new();
    for part in query.split('&') {
        let Some(eq) = part.find('=') else { return fail(ErrorCode::Malformed, "setup QR field without =") };
        let k = &part[..eq];
        if fields.contains_key(k) {
            return fail(ErrorCode::Malformed, "duplicate setup QR field");
        }
        fields.insert(k, pct_decode(&part[eq + 1..])?);
    }
    let (Some(server), Some(token), Some(sk)) =
        (fields.remove("server"), fields.remove("token"), fields.remove("sk"))
    else {
        return fail(ErrorCode::Malformed, "setup QR needs server, token and sk");
    };
    check_server_url(&server, ErrorCode::Malformed)?;
    Ok(SetupPayload { server, token, secret_key: parse_secret_key(&sk)? })
}
