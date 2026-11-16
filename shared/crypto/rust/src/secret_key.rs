//! The Secret Key (SPEC.md §3): 128 random bits plus the 6-character public
//! account id, shown as `R1-AAAAAA-DDDDDD-DDDDD-DDDDD-DDDDD-DDDDD-CCCCC`.
use std::fmt;

use zeroize::Zeroizing;

use crate::error::{fail, ErrorCode, Result};
use crate::password::is_white_space;
use crate::primitives::{ct_eq, random_array, sha256};

pub const CROCKFORD: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";
pub const SECRET_KEY_VERSION: &str = "R1";
pub const SECRET_KEY_BYTES: usize = 16;
pub const ACCOUNT_ID_LEN: usize = 6;
const DATA_LEN: usize = 26;
const CHECK_LEN: usize = 5;

/// A parsed Secret Key. `Debug` never prints the secret bits.
#[derive(Clone)]
pub struct SecretKey {
    account_id: String,
    bytes: Zeroizing<[u8; SECRET_KEY_BYTES]>,
}

impl SecretKey {
    /// `account_id` must be 6 upper-case Crockford characters.
    pub fn new(account_id: &str, bytes: [u8; SECRET_KEY_BYTES]) -> Result<SecretKey> {
        if !is_account_id(account_id) {
            return fail(ErrorCode::InvalidArgument, "account id");
        }
        Ok(SecretKey { account_id: account_id.to_owned(), bytes: Zeroizing::new(bytes) })
    }
    /// Public; also stored in the keyset.
    pub fn account_id(&self) -> &str {
        &self.account_id
    }
    /// The 128 secret bits.
    pub fn bytes(&self) -> &[u8; SECRET_KEY_BYTES] {
        &self.bytes
    }
}

impl fmt::Debug for SecretKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SecretKey")
            .field("account_id", &self.account_id)
            .field("bytes", &"[redacted]")
            .finish()
    }
}

fn crockford_index(c: u8) -> Option<u8> {
    CROCKFORD.iter().position(|&x| x == c).map(|i| i as u8)
}

pub fn is_account_id(s: &str) -> bool {
    s.len() == ACCOUNT_ID_LEN && s.bytes().all(|c| crockford_index(c).is_some())
}

pub fn generate_account_id() -> String {
    // 256 is a multiple of 32, so `byte & 31` is uniform.
    random_array::<ACCOUNT_ID_LEN>().iter().map(|b| CROCKFORD[(b & 31) as usize] as char).collect()
}

/// A new Secret Key. Pass `account_id` to keep the account's id (§5.5, §5.7).
pub fn generate_secret_key(account_id: Option<&str>) -> Result<SecretKey> {
    let id = match account_id {
        Some(a) => a.to_owned(),
        None => generate_account_id(),
    };
    SecretKey::new(&id, random_array())
}

/// Bytes → Crockford base32, big-endian bit order, zero-padded to a 5-bit boundary.
pub fn crockford_encode(bytes: &[u8]) -> String {
    let mut out = String::new();
    let mut acc: u32 = 0;
    let mut bits = 0;
    for &b in bytes {
        acc = (acc << 8) | b as u32;
        bits += 8;
        while bits >= 5 {
            out.push(CROCKFORD[((acc >> (bits - 5)) & 31) as usize] as char);
            bits -= 5;
        }
        acc &= (1 << bits) - 1;
    }
    if bits > 0 {
        out.push(CROCKFORD[((acc << (5 - bits)) & 31) as usize] as char);
    }
    out
}

/// The first 25 bits of SHA-256("R1" ‖ account ‖ data) as 5 characters.
fn checksum(account_id: &str, data: &str) -> [u8; CHECK_LEN] {
    let mut input = Zeroizing::new(Vec::with_capacity(2 + ACCOUNT_ID_LEN + DATA_LEN));
    input.extend_from_slice(SECRET_KEY_VERSION.as_bytes());
    input.extend_from_slice(account_id.as_bytes());
    input.extend_from_slice(data.as_bytes());
    let h = sha256(&input);
    let n: u32 = (h[0] as u32) << 17 | (h[1] as u32) << 9 | (h[2] as u32) << 1 | (h[3] as u32) >> 7;
    let mut out = [0u8; CHECK_LEN];
    for (i, o) in out.iter_mut().enumerate() {
        *o = CROCKFORD[((n >> ((CHECK_LEN - 1 - i) * 5)) & 31) as usize];
    }
    out
}

/// `R1-AAAAAA-DDDDDD-DDDDD-DDDDD-DDDDD-DDDDD-CCCCC` (SPEC.md §3.2).
pub fn format_secret_key(sk: &SecretKey) -> String {
    let data = Zeroizing::new(crockford_encode(sk.bytes()));
    let check = checksum(&sk.account_id, &data);
    let mut tail = Zeroizing::new(data.as_bytes().to_vec());
    tail.extend_from_slice(&check);
    let t = std::str::from_utf8(&tail).expect("ASCII");
    format!(
        "{}-{}-{}-{}-{}-{}-{}-{}",
        SECRET_KEY_VERSION,
        sk.account_id,
        &t[0..6],
        &t[6..11],
        &t[11..16],
        &t[16..21],
        &t[21..26],
        &t[26..31]
    )
}

/// Normalise one input character to the canonical alphabet (ASCII-only folding; O→0, I/L→1).
fn canon_char(c: char) -> Option<u8> {
    if !c.is_ascii() {
        return None;
    }
    let u = (c as u8).to_ascii_uppercase();
    let u = match u {
        b'O' => b'0',
        b'I' | b'L' => b'1',
        x => x,
    };
    crockford_index(u).map(|_| u)
}

/// Parse what a person typed or a QR carried (SPEC.md §3.3).
pub fn parse_secret_key(input: &str) -> Result<SecretKey> {
    // Separators: '-' and the §1 White_Space set, nothing else (U+FEFF is not one).
    let compact: Vec<char> = input.chars().filter(|&c| c != '-' && !is_white_space(c)).collect();
    if compact.len() < 2 {
        return fail(ErrorCode::BadSecretKey, "too short");
    }
    let v0 = canon_char(compact[0]).map(|b| b as char).unwrap_or(compact[0]);
    if v0 != 'R' || !compact[1].is_ascii_digit() {
        return fail(ErrorCode::BadSecretKey, "missing version");
    }
    if compact[1] != '1' {
        return fail(ErrorCode::UnsupportedVersion, "secret key version");
    }
    let rest = &compact[2..];
    if rest.len() != ACCOUNT_ID_LEN + DATA_LEN + CHECK_LEN {
        return fail(ErrorCode::BadSecretKey, "wrong length");
    }
    let mut canon = Zeroizing::new(Vec::with_capacity(rest.len()));
    for &c in rest {
        match canon_char(c) {
            Some(k) => canon.push(k),
            None => return fail(ErrorCode::BadSecretKey, "character outside the alphabet"),
        }
    }
    let account_id = std::str::from_utf8(&canon[..ACCOUNT_ID_LEN]).expect("ASCII");
    let data = std::str::from_utf8(&canon[ACCOUNT_ID_LEN..ACCOUNT_ID_LEN + DATA_LEN]).expect("ASCII");
    let check = &canon[ACCOUNT_ID_LEN + DATA_LEN..];
    // 26 characters = 130 bits; the last 2 are padding and must be zero.
    let last = crockford_index(data.as_bytes()[DATA_LEN - 1]).expect("canonical");
    if last & 3 != 0 {
        return fail(ErrorCode::BadSecretKey, "non-zero padding bits");
    }
    if !ct_eq(&checksum(account_id, data), check) {
        return fail(ErrorCode::BadSecretKey, "checksum");
    }
    let mut bytes = Zeroizing::new([0u8; SECRET_KEY_BYTES]);
    let mut acc: u32 = 0;
    let mut bits = 0;
    let mut o = 0;
    for &c in data.as_bytes() {
        acc = (acc << 5) | crockford_index(c).expect("canonical") as u32;
        bits += 5;
        if bits >= 8 {
            if o < SECRET_KEY_BYTES {
                bytes[o] = ((acc >> (bits - 8)) & 255) as u8;
                o += 1;
            }
            bits -= 8;
        }
        acc &= (1 << bits) - 1;
    }
    SecretKey::new(account_id, *bytes)
}
