//! Two-secret key derivation (SPEC.md §4), after 1Password's 2SKD:
//!
//! ```text
//! pSalt = HKDF-SHA256(ikm = salt, salt = accountId, info = "raven 2skd v1 salt", 32)
//! p     = PBKDF2-HMAC-SHA256(preparedPassword, pSalt, iterations, 32)
//! s     = HKDF-SHA256(ikm = secretKey, salt = accountId, info = "raven 2skd v1 secret key", 32)
//! AUK   = p XOR s
//! ```
use zeroize::Zeroizing;

use crate::error::{fail, ErrorCode, Result};
use crate::password::prepare_password;
use crate::primitives::{hkdf_sha256, pbkdf2_sha256, KEY_LEN};
use crate::secret_key::SecretKey;

pub const KDF_ALG: &str = "pbkdf2-sha256";
/// D1: what writers use.
pub const PBKDF2_ITERATIONS: u32 = 650_000;
/// What readers accept (§5.3 step 4).
pub const PBKDF2_MIN_ITERATIONS: u32 = 650_000;
pub const PBKDF2_MAX_ITERATIONS: u32 = 10_000_000;
pub const KDF_SALT_LEN: usize = 16;

/// Every intermediate, so vectors can pin each step. App code uses [`derive_auk`].
pub struct AukParts {
    pub prepared_password: Zeroizing<Vec<u8>>,
    pub p_salt: Zeroizing<Vec<u8>>,
    pub p: Zeroizing<Vec<u8>>,
    pub s: Zeroizing<Vec<u8>>,
    pub auk: Zeroizing<[u8; KEY_LEN]>,
}

impl std::fmt::Debug for AukParts {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("AukParts([redacted])")
    }
}

pub fn derive_auk_parts(password: &str, sk: &SecretKey, salt: &[u8], iterations: u32) -> Result<AukParts> {
    if salt.len() != KDF_SALT_LEN {
        return fail(ErrorCode::InvalidArgument, "kdf salt must be 16 bytes");
    }
    if iterations < 1 {
        return fail(ErrorCode::InvalidArgument, "iterations");
    }
    let prepared_password = prepare_password(password)?;
    let acct = sk.account_id().as_bytes();
    let p_salt = hkdf_sha256(salt, acct, b"raven 2skd v1 salt", 32)?;
    let p = pbkdf2_sha256(&prepared_password, &p_salt, iterations, 32)?;
    let s = hkdf_sha256(sk.bytes(), acct, b"raven 2skd v1 secret key", 32)?;
    let mut auk = Zeroizing::new([0u8; KEY_LEN]);
    for i in 0..KEY_LEN {
        auk[i] = p[i] ^ s[i];
    }
    Ok(AukParts { prepared_password, p_salt, p, s, auk })
}

/// The Account Unlock Key. Wiped when the returned value drops.
pub fn derive_auk(
    password: &str,
    sk: &SecretKey,
    salt: &[u8],
    iterations: u32,
) -> Result<Zeroizing<[u8; KEY_LEN]>> {
    Ok(derive_auk_parts(password, sk, salt, iterations)?.auk)
}
