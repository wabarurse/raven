//! The closed set of failure codes (SPEC.md §9). Every port maps its errors onto
//! these exact strings, so a negative vector's `"error"` means the same thing in
//! TypeScript, Rust and Swift.
use std::borrow::Cow;
use std::fmt;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ErrorCode {
    /// Empty after password preparation (§2.1).
    BadPassword,
    /// Secret Key syntax, alphabet, padding or checksum (§3).
    BadSecretKey,
    /// The Secret Key's account id isn't the keyset's.
    WrongAccount,
    /// A keyset wrap failed its tag: wrong password or wrong Secret Key.
    UnlockFailed,
    /// Keyset structure or range (§5.3).
    BadKeyset,
    /// The keyset's kdf `alg` is unknown.
    UnsupportedKdf,
    /// Unknown keyset format, envelope version byte, Secret Key version or setup QR version.
    UnsupportedVersion,
    /// The envelope's kid isn't in the vault.
    UnknownKid,
    /// Sealing with an item key opened from a retired kid or replaced by a re-key (§5.7).
    RetiredItemKey,
    /// An item's fields carry different item keys (§5.7).
    ItemKeyMismatch,
    /// Dropping retired keys before every item was verified re-keyed (§5.7).
    RekeyIncomplete,
    /// No kid left (65535 used) for a rotation or re-key (§5.5).
    KidExhausted,
    /// An attempt to seal under a retired kid (§5.7).
    RetiredKid,
    /// The keyset is older than one this device accepted (§5.8).
    KeysetRollback,
    /// A writer refusing a keyset with an unlock method it doesn't implement (§5.1, §5.5).
    UnknownUnlockMethod,
    /// A non-envelope value in an encrypted field while in strict mode (§6.4).
    PlaintextRejected,
    /// The setup QR server is `http://` on a non-loopback host (§8).
    InsecureServer,
    /// Envelope, blob or QR syntax or structure.
    Malformed,
    /// An AES-GCM tag failed.
    DecryptFailed,
    /// A caller error: bad type/field pair, id, key length or kid.
    InvalidArgument,
}

impl ErrorCode {
    pub const ALL: [ErrorCode; 20] = [
        ErrorCode::BadPassword,
        ErrorCode::BadSecretKey,
        ErrorCode::WrongAccount,
        ErrorCode::UnlockFailed,
        ErrorCode::BadKeyset,
        ErrorCode::UnsupportedKdf,
        ErrorCode::UnsupportedVersion,
        ErrorCode::UnknownKid,
        ErrorCode::RetiredItemKey,
        ErrorCode::ItemKeyMismatch,
        ErrorCode::RekeyIncomplete,
        ErrorCode::KidExhausted,
        ErrorCode::RetiredKid,
        ErrorCode::KeysetRollback,
        ErrorCode::UnknownUnlockMethod,
        ErrorCode::PlaintextRejected,
        ErrorCode::InsecureServer,
        ErrorCode::Malformed,
        ErrorCode::DecryptFailed,
        ErrorCode::InvalidArgument,
    ];

    /// The SPEC.md §9 string.
    pub fn as_str(self) -> &'static str {
        match self {
            ErrorCode::BadPassword => "bad_password",
            ErrorCode::BadSecretKey => "bad_secret_key",
            ErrorCode::WrongAccount => "wrong_account",
            ErrorCode::UnlockFailed => "unlock_failed",
            ErrorCode::BadKeyset => "bad_keyset",
            ErrorCode::UnsupportedKdf => "unsupported_kdf",
            ErrorCode::UnsupportedVersion => "unsupported_version",
            ErrorCode::UnknownKid => "unknown_kid",
            ErrorCode::RetiredItemKey => "retired_item_key",
            ErrorCode::ItemKeyMismatch => "item_key_mismatch",
            ErrorCode::RekeyIncomplete => "rekey_incomplete",
            ErrorCode::KidExhausted => "kid_exhausted",
            ErrorCode::RetiredKid => "retired_kid",
            ErrorCode::KeysetRollback => "keyset_rollback",
            ErrorCode::UnknownUnlockMethod => "unknown_unlock_method",
            ErrorCode::PlaintextRejected => "plaintext_rejected",
            ErrorCode::InsecureServer => "insecure_server",
            ErrorCode::Malformed => "malformed",
            ErrorCode::DecryptFailed => "decrypt_failed",
            ErrorCode::InvalidArgument => "invalid_argument",
        }
    }

    pub fn parse(s: &str) -> Option<ErrorCode> {
        ErrorCode::ALL.into_iter().find(|c| c.as_str() == s)
    }
}

impl fmt::Display for ErrorCode {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// A failure with its SPEC.md §9 code. The message never contains key material.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CryptoError {
    code: ErrorCode,
    message: Cow<'static, str>,
}

impl CryptoError {
    pub fn new(code: ErrorCode, message: impl Into<Cow<'static, str>>) -> Self {
        CryptoError { code, message: message.into() }
    }
    pub fn code(&self) -> ErrorCode {
        self.code
    }
    pub fn message(&self) -> &str {
        &self.message
    }
}

impl fmt::Display for CryptoError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        if self.message.is_empty() {
            write!(f, "{}", self.code)
        } else {
            write!(f, "{}: {}", self.code, self.message)
        }
    }
}

impl std::error::Error for CryptoError {}

pub type Result<T> = std::result::Result<T, CryptoError>;

pub(crate) fn fail<T>(code: ErrorCode, message: impl Into<Cow<'static, str>>) -> Result<T> {
    Err(CryptoError::new(code, message))
}
