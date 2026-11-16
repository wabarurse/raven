//! Thin wrappers over ring (SPEC.md §0). Nothing here is a home-made primitive:
//! AES-256-GCM, HKDF-SHA256, PBKDF2-HMAC-SHA256, SHA-256 and the OS CSPRNG all
//! come from ring; the constant-time comparison comes from `subtle`.
//!
//! A sealed box is `nonce[12] ‖ ciphertext ‖ tag[16]` (SPEC.md §1).
use std::num::NonZeroU32;

use ring::aead::{self, Aad, LessSafeKey, Nonce, UnboundKey, AES_256_GCM};
use ring::rand::{SecureRandom, SystemRandom};
use ring::{digest, hkdf, pbkdf2};
use subtle::ConstantTimeEq;
use zeroize::Zeroizing;

use crate::error::{fail, ErrorCode, Result};

pub const NONCE_LEN: usize = 12;
pub const TAG_LEN: usize = 16;
pub const KEY_LEN: usize = 32;

/// `n` bytes from the OS CSPRNG (`getrandom` via ring).
pub fn random_bytes(n: usize) -> Vec<u8> {
    let mut b = vec![0u8; n];
    SystemRandom::new().fill(&mut b).expect("the OS CSPRNG failed");
    b
}

pub fn random_array<const N: usize>() -> [u8; N] {
    let mut b = [0u8; N];
    SystemRandom::new().fill(&mut b).expect("the OS CSPRNG failed");
    b
}

/// A 32-byte AES-256-GCM key, ready to use (ring keeps its own copy of the schedule).
pub(crate) struct AeadKey(LessSafeKey);

impl AeadKey {
    pub(crate) fn new(raw: &[u8]) -> Result<AeadKey> {
        if raw.len() != KEY_LEN {
            return fail(ErrorCode::InvalidArgument, "AES-256 key must be 32 bytes");
        }
        let unbound = UnboundKey::new(&AES_256_GCM, raw)
            .map_err(|_| crate::error::CryptoError::new(ErrorCode::InvalidArgument, "AES-256 key"))?;
        Ok(AeadKey(LessSafeKey::new(unbound)))
    }

    /// AES-256-GCM encrypt; returns ciphertext‖tag (no nonce).
    pub(crate) fn encrypt(&self, nonce: &[u8; NONCE_LEN], plaintext: &[u8], aad: &[u8]) -> Vec<u8> {
        let mut buf = Vec::with_capacity(plaintext.len() + TAG_LEN);
        buf.extend_from_slice(plaintext);
        self.0
            .seal_in_place_append_tag(Nonce::assume_unique_for_key(*nonce), Aad::from(aad), &mut buf)
            .expect("AES-GCM input within limits");
        buf
    }

    /// AES-256-GCM decrypt of ciphertext‖tag. A tag failure is `decrypt_failed`.
    pub(crate) fn decrypt(&self, nonce: &[u8; NONCE_LEN], ct_and_tag: &[u8], aad: &[u8]) -> Result<Vec<u8>> {
        if ct_and_tag.len() < TAG_LEN {
            return fail(ErrorCode::Malformed, "ciphertext shorter than the tag");
        }
        let mut buf = ct_and_tag.to_vec();
        let n = self
            .0
            .open_in_place(Nonce::assume_unique_for_key(*nonce), Aad::from(aad), &mut buf)
            .map_err(|_| crate::error::CryptoError::new(ErrorCode::DecryptFailed, ""))?
            .len();
        buf.truncate(n);
        Ok(buf)
    }
}

/// Sealed box = nonce‖ciphertext‖tag.
pub(crate) fn seal(key: &[u8], nonce: &[u8; NONCE_LEN], plaintext: &[u8], aad: &[u8]) -> Result<Vec<u8>> {
    let k = AeadKey::new(key)?;
    let mut out = Vec::with_capacity(NONCE_LEN + plaintext.len() + TAG_LEN);
    out.extend_from_slice(nonce);
    out.extend_from_slice(&k.encrypt(nonce, plaintext, aad));
    Ok(out)
}

/// Opens a sealed box. The plaintext comes back in a buffer that is wiped on drop.
pub(crate) fn open(key: &[u8], sealed: &[u8], aad: &[u8]) -> Result<Zeroizing<Vec<u8>>> {
    if sealed.len() < NONCE_LEN + TAG_LEN {
        return fail(ErrorCode::Malformed, "sealed box too short");
    }
    let k = AeadKey::new(key)?;
    let nonce: [u8; NONCE_LEN] = sealed[..NONCE_LEN].try_into().expect("12 bytes");
    Ok(Zeroizing::new(k.decrypt(&nonce, &sealed[NONCE_LEN..], aad)?))
}

struct Len(usize);
impl hkdf::KeyType for Len {
    fn len(&self) -> usize {
        self.0
    }
}

/// HKDF-SHA256 (RFC 5869). `length` ≤ 255·32.
pub fn hkdf_sha256(ikm: &[u8], salt: &[u8], info: &[u8], length: usize) -> Result<Zeroizing<Vec<u8>>> {
    if length == 0 || length > 255 * 32 {
        return fail(ErrorCode::InvalidArgument, "HKDF output length");
    }
    let prk = hkdf::Salt::new(hkdf::HKDF_SHA256, salt).extract(ikm);
    let info = [info];
    let okm = prk
        .expand(&info, Len(length))
        .map_err(|_| crate::error::CryptoError::new(ErrorCode::InvalidArgument, "HKDF expand"))?;
    let mut out = Zeroizing::new(vec![0u8; length]);
    okm.fill(&mut out)
        .map_err(|_| crate::error::CryptoError::new(ErrorCode::InvalidArgument, "HKDF fill"))?;
    Ok(out)
}

/// PBKDF2-HMAC-SHA256.
pub fn pbkdf2_sha256(
    password: &[u8],
    salt: &[u8],
    iterations: u32,
    length: usize,
) -> Result<Zeroizing<Vec<u8>>> {
    let Some(it) = NonZeroU32::new(iterations) else {
        return fail(ErrorCode::InvalidArgument, "iterations");
    };
    if length == 0 {
        return fail(ErrorCode::InvalidArgument, "PBKDF2 output length");
    }
    let mut out = Zeroizing::new(vec![0u8; length]);
    pbkdf2::derive(pbkdf2::PBKDF2_HMAC_SHA256, it, salt, password, &mut out);
    Ok(out)
}

pub fn sha256(data: &[u8]) -> [u8; 32] {
    digest::digest(&digest::SHA256, data).as_ref().try_into().expect("32 bytes")
}

/// Constant-time equality (`subtle`). Lengths are not secret.
pub fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && bool::from(a.ct_eq(b))
}

// The AEAD algorithm's fixed sizes, checked once at compile time.
const _: () = assert!(aead::NONCE_LEN == NONCE_LEN);
