//! `RVB1` blobs (SPEC.md §7): files, drawings, previews, page backgrounds and page photos.
//! A STREAM construction over AES-256-GCM: fixed 1 MiB plaintext chunks, nonce = 88-bit
//! big-endian chunk counter ‖ last-chunk flag.
//!
//! ```text
//! "RVB1" ‖ salt[32] ‖ chunk₀ ‖ … ‖ chunkₙ₋₁
//! blobKey = HKDF-SHA256(ikm = IK, salt, info = "raven blob v1|<type>|<itemId>|<blobId>|<kind>", 32)
//! chunkᵢ  = AES-256-GCM(blobKey, nonce = u88be(i) ‖ last, plain[i·2²⁰ …], aad = "")
//! ```
//!
//! [`encrypt_blob`] / [`decrypt_blob`] work on whole buffers and follow §7.2's error order
//! exactly. [`BlobEncryptor`] / [`BlobDecryptor`] stream: they never release a chunk's
//! plaintext before its tag verifies and fail if the input ends without a chunk marked last.
use std::io::{Read, Write};

use crate::envelope::{canonical_id, item_key_fingerprint, ItemType};
use crate::error::{fail, CryptoError, ErrorCode, Result};
use crate::keyset::Vault;
use crate::primitives::{hkdf_sha256, random_array, AeadKey, KEY_LEN, NONCE_LEN, TAG_LEN};

pub const RVB1_MAGIC: &[u8; 4] = b"RVB1";
pub const BLOB_SALT_LEN: usize = 32;
pub const RVB1_HEADER_LEN: usize = 4 + BLOB_SALT_LEN; // 36
/// 1 MiB of plaintext per chunk.
pub const CHUNK_SIZE: usize = 1 << 20;
const SEGMENT: usize = CHUNK_SIZE + TAG_LEN;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum BlobKind {
    Original,
    Drawing,
    Preview,
    Background,
    Image,
}

impl BlobKind {
    pub fn as_str(self) -> &'static str {
        match self {
            BlobKind::Original => "original",
            BlobKind::Drawing => "drawing",
            BlobKind::Preview => "preview",
            BlobKind::Background => "background",
            BlobKind::Image => "image",
        }
    }
    /// An unknown kind is `invalid_argument`.
    pub fn parse(s: &str) -> Result<BlobKind> {
        match s {
            "original" => Ok(BlobKind::Original),
            "drawing" => Ok(BlobKind::Drawing),
            "preview" => Ok(BlobKind::Preview),
            "background" => Ok(BlobKind::Background),
            "image" => Ok(BlobKind::Image),
            _ => fail(ErrorCode::InvalidArgument, "blob kind"),
        }
    }
}

/// Which item a blob belongs to. Files: item id = blob id = file id. Hnote pages: item id =
/// notebook, blob id = page (or image) id.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BlobRef {
    pub item_type: ItemType,
    pub item_id: String,
    pub blob_id: String,
    pub kind: BlobKind,
}

impl BlobRef {
    pub fn new(item_type: ItemType, item_id: &str, blob_id: &str, kind: BlobKind) -> BlobRef {
        BlobRef { item_type, item_id: item_id.to_owned(), blob_id: blob_id.to_owned(), kind }
    }
}

/// HKDF info; only `file` and `hnote` own blobs (§7.1).
fn blob_info(r: &BlobRef) -> Result<Vec<u8>> {
    if r.item_type == ItemType::Note {
        return fail(ErrorCode::InvalidArgument, "blob type must be file or hnote");
    }
    Ok(format!(
        "raven blob v1|{}|{}|{}|{}",
        r.item_type.as_str(),
        canonical_id(&r.item_id)?,
        canonical_id(&r.blob_id)?,
        r.kind.as_str()
    )
    .into_bytes())
}

fn blob_key(ik: &[u8], salt: &[u8], info: &[u8]) -> Result<AeadKey> {
    let k = hkdf_sha256(ik, salt, info, KEY_LEN)?;
    AeadKey::new(&k)
}

fn chunk_nonce(i: u64, last: bool) -> [u8; NONCE_LEN] {
    let mut n = [0u8; NONCE_LEN];
    n[3..11].copy_from_slice(&i.to_be_bytes()); // u88-be: bytes 0..3 stay zero
    n[11] = u8::from(last);
    n
}

fn check_ik(ik: &[u8]) -> Result<()> {
    if ik.len() != KEY_LEN {
        return fail(ErrorCode::InvalidArgument, "item key must be 32 bytes");
    }
    Ok(())
}

pub fn is_rvb1(b: &[u8]) -> bool {
    b.len() >= 4 && &b[..4] == RVB1_MAGIC
}

/// The encrypted size of `len` plaintext bytes: `36 + len + 16·max(1, ⌈len / 2^20⌉)`.
pub fn encrypted_len(len: u64) -> u64 {
    let n = len.div_ceil(CHUNK_SIZE as u64).max(1);
    RVB1_HEADER_LEN as u64 + len + TAG_LEN as u64 * n
}

/// Encrypt a whole buffer with a fresh random salt. A retired item key is `retired_item_key`.
pub fn encrypt_blob(vault: &Vault, ik: &[u8], r: &BlobRef, plain: &[u8]) -> Result<Vec<u8>> {
    encrypt_blob_impl(vault, ik, r, plain, None)
}

/// [`encrypt_blob`] with a fixed salt (test vectors only).
#[cfg(feature = "test-vectors")]
pub fn encrypt_blob_with_salt(
    vault: &Vault,
    ik: &[u8],
    r: &BlobRef,
    plain: &[u8],
    salt: [u8; BLOB_SALT_LEN],
) -> Result<Vec<u8>> {
    encrypt_blob_impl(vault, ik, r, plain, Some(salt))
}

pub(crate) fn encrypt_blob_impl(
    vault: &Vault,
    ik: &[u8],
    r: &BlobRef,
    plain: &[u8],
    salt: Option<[u8; BLOB_SALT_LEN]>,
) -> Result<Vec<u8>> {
    let mut e = BlobEncryptor::salted(vault, ik, r, salt.unwrap_or_else(random_array))?;
    let mut out = Vec::with_capacity(encrypted_len(plain.len() as u64) as usize);
    out.extend(e.update(plain)?);
    out.extend(e.finish()?);
    Ok(out)
}

/// Decrypt a whole buffer: structural checks first (`malformed`), then each chunk's tag
/// (`decrypt_failed`), in the order SPEC.md §7.2 lists.
pub fn decrypt_blob(ik: &[u8], r: &BlobRef, data: &[u8]) -> Result<Vec<u8>> {
    let info = blob_info(r)?;
    check_ik(ik)?;
    if !is_rvb1(data) {
        return fail(ErrorCode::Malformed, "not an RVB1 blob");
    }
    if data.len() < RVB1_HEADER_LEN + TAG_LEN {
        return fail(ErrorCode::Malformed, "RVB1 blob too short");
    }
    let body = data.len() - RVB1_HEADER_LEN;
    let n = body.div_ceil(SEGMENT);
    let last_len = body - (n - 1) * SEGMENT;
    if last_len < TAG_LEN {
        return fail(ErrorCode::Malformed, "final chunk shorter than a tag");
    }
    if n > 1 && last_len == TAG_LEN {
        return fail(ErrorCode::Malformed, "empty final chunk after a full one");
    }
    let key = blob_key(ik, &data[4..RVB1_HEADER_LEN], &info)?;
    let mut out = Vec::with_capacity(body - n * TAG_LEN);
    for i in 0..n {
        let start = RVB1_HEADER_LEN + i * SEGMENT;
        let seg = &data[start..data.len().min(start + SEGMENT)];
        out.extend(key.decrypt(&chunk_nonce(i as u64, i == n - 1), seg, &[])?);
    }
    Ok(out)
}

/// "Lost a device", blob step (SPEC.md §7.3): decrypt under the old item key, encrypt under the
/// new one with a fresh random salt.
pub fn rekey_blob(vault: &Vault, old_ik: &[u8], new_ik: &[u8], r: &BlobRef, data: &[u8]) -> Result<Vec<u8>> {
    rekey_blob_impl(vault, old_ik, new_ik, r, data, None)
}

/// [`rekey_blob`] with a fixed salt (test vectors only).
#[cfg(feature = "test-vectors")]
pub fn rekey_blob_with_salt(
    vault: &Vault,
    old_ik: &[u8],
    new_ik: &[u8],
    r: &BlobRef,
    data: &[u8],
    salt: [u8; BLOB_SALT_LEN],
) -> Result<Vec<u8>> {
    rekey_blob_impl(vault, old_ik, new_ik, r, data, Some(salt))
}

fn rekey_blob_impl(
    vault: &Vault,
    old_ik: &[u8],
    new_ik: &[u8],
    r: &BlobRef,
    data: &[u8],
    salt: Option<[u8; BLOB_SALT_LEN]>,
) -> Result<Vec<u8>> {
    let plain = zeroize::Zeroizing::new(decrypt_blob(old_ik, r, data)?);
    encrypt_blob_impl(vault, new_ik, r, &plain, salt)
}

/// How many leading bytes [`check_blob_key`] needs: the header plus the first chunk (or the whole
/// blob if shorter).
pub fn blob_key_check_length(total_len: u64) -> u64 {
    total_len.min((RVB1_HEADER_LEN + SEGMENT) as u64)
}

/// SPEC.md §7.4: does this blob open under `ik`? Authenticates only the first chunk, from the
/// blob's first `blob_key_check_length(total_len)` bytes. Structural errors are `malformed`, a
/// wrong key (or a tampered first chunk) `decrypt_failed`.
pub fn check_blob_key(ik: &[u8], r: &BlobRef, head: &[u8], total_len: u64) -> Result<()> {
    let info = blob_info(r)?;
    check_ik(ik)?;
    if head.len() as u64 != blob_key_check_length(total_len) {
        return fail(ErrorCode::InvalidArgument, "head must be blob_key_check_length(total_len) bytes");
    }
    if total_len <= (RVB1_HEADER_LEN + SEGMENT) as u64 {
        return decrypt_blob(ik, r, head).map(|_| ());
    }
    if !is_rvb1(head) {
        return fail(ErrorCode::Malformed, "not an RVB1 blob");
    }
    let body = total_len - RVB1_HEADER_LEN as u64;
    let n = body.div_ceil(SEGMENT as u64);
    let last_len = body - (n - 1) * SEGMENT as u64;
    if last_len <= TAG_LEN as u64 {
        return fail(ErrorCode::Malformed, "bad final chunk length");
    }
    let key = blob_key(ik, &head[4..RVB1_HEADER_LEN], &info)?;
    key.decrypt(&chunk_nonce(0, false), &head[RVB1_HEADER_LEN..], &[]).map(|_| ())
}

/// Streaming encryption. Feed plaintext with [`update`](Self::update), then call
/// [`finish`](Self::finish); concatenating every returned buffer gives the blob. `finish` takes
/// the encryptor by value, so it can't be fed or finished again (that would reuse the final
/// chunk's nonce):
///
/// ```compile_fail,E0382
/// # use raven_crypto::*;
/// # let vault = Vault::from_raw_keys("B4VEN2", 1, [(1, [1u8; 32])], []).unwrap();
/// # let ik = new_item_key();
/// # let r = BlobRef::new(ItemType::File, "f", "f", BlobKind::Original);
/// let mut e = BlobEncryptor::new(&vault, &ik[..], &r).unwrap();
/// let _ = e.finish();
/// let _ = e.update(b"more"); // error[E0382]: borrow of moved value: `e`
/// ```
///
/// Each call costs time linear in its input: full chunks are sealed straight from `data`, and
/// only the tail (at most one chunk) is buffered.
pub struct BlobEncryptor {
    key: AeadKey,
    header: Option<[u8; RVB1_HEADER_LEN]>,
    buf: Vec<u8>,
    counter: u64,
}

impl BlobEncryptor {
    /// A fresh random salt. A retired item key (§5.7.1) is `retired_item_key`.
    pub fn new(vault: &Vault, ik: &[u8], r: &BlobRef) -> Result<BlobEncryptor> {
        BlobEncryptor::salted(vault, ik, r, random_array())
    }

    /// A fixed salt (test vectors only).
    #[cfg(feature = "test-vectors")]
    pub fn with_salt(
        vault: &Vault,
        ik: &[u8],
        r: &BlobRef,
        salt: [u8; BLOB_SALT_LEN],
    ) -> Result<BlobEncryptor> {
        BlobEncryptor::salted(vault, ik, r, salt)
    }

    fn salted(vault: &Vault, ik: &[u8], r: &BlobRef, salt: [u8; BLOB_SALT_LEN]) -> Result<BlobEncryptor> {
        let info = blob_info(r)?;
        check_ik(ik)?;
        if vault.is_retired_item_key(&item_key_fingerprint(ik)) {
            return fail(ErrorCode::RetiredItemKey, "this item key predates a lost-device re-key");
        }
        let mut header = [0u8; RVB1_HEADER_LEN];
        header[..4].copy_from_slice(RVB1_MAGIC);
        header[4..].copy_from_slice(&salt);
        Ok(BlobEncryptor {
            key: blob_key(ik, &salt, &info)?,
            header: Some(header),
            buf: Vec::new(),
            counter: 0,
        })
    }

    fn take_header(&mut self, out: &mut Vec<u8>) {
        if let Some(h) = self.header.take() {
            out.extend_from_slice(&h);
        }
    }

    /// Emits the header and every full chunk that is known not to be the last.
    pub fn update(&mut self, data: &[u8]) -> Result<Vec<u8>> {
        let mut out =
            Vec::with_capacity(data.len() + TAG_LEN * (data.len() / CHUNK_SIZE + 2) + RVB1_HEADER_LEN);
        self.take_header(&mut out);
        // A full chunk is only sealed once at least one more byte exists, so the final chunk
        // (marked last) is never empty unless the whole blob is.
        let mut data = data;
        if !self.buf.is_empty() {
            let take = (CHUNK_SIZE - self.buf.len()).min(data.len());
            self.buf.extend_from_slice(&data[..take]);
            data = &data[take..];
            if data.is_empty() {
                return Ok(out);
            }
            out.extend(self.key.encrypt(&chunk_nonce(self.counter, false), &self.buf, &[]));
            zeroize::Zeroize::zeroize(&mut self.buf);
            self.buf.clear();
            self.counter += 1;
        }
        while data.len() > CHUNK_SIZE {
            out.extend(self.key.encrypt(&chunk_nonce(self.counter, false), &data[..CHUNK_SIZE], &[]));
            data = &data[CHUNK_SIZE..];
            self.counter += 1;
        }
        self.buf.extend_from_slice(data);
        Ok(out)
    }

    /// Seals the final chunk (marked last).
    pub fn finish(mut self) -> Result<Vec<u8>> {
        let mut out = Vec::new();
        self.take_header(&mut out);
        out.extend(self.key.encrypt(&chunk_nonce(self.counter, true), &self.buf, &[]));
        zeroize::Zeroize::zeroize(&mut self.buf);
        Ok(out)
    }
}

impl std::fmt::Debug for BlobEncryptor {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("BlobEncryptor").field("chunks", &self.counter).field("key", &"[redacted]").finish()
    }
}

/// Streaming decryption. Every buffer [`update`](Self::update) returns is verified plaintext.
///
/// The structural errors of §7.2 that depend on the total length (a final segment under 16
/// bytes, an empty final chunk after a full one) can only be seen at [`finish`](Self::finish),
/// so for an input that is both tampered in an early chunk and structurally broken at the end
/// a stream reports `decrypt_failed` where [`decrypt_blob`] reports `malformed`.
pub struct BlobDecryptor {
    ik: zeroize::Zeroizing<Vec<u8>>,
    info: Vec<u8>,
    key: Option<AeadKey>,
    buf: Vec<u8>,
    counter: u64,
    failed: Option<CryptoError>,
}

impl BlobDecryptor {
    pub fn new(ik: &[u8], r: &BlobRef) -> Result<BlobDecryptor> {
        let info = blob_info(r)?;
        check_ik(ik)?;
        Ok(BlobDecryptor {
            ik: zeroize::Zeroizing::new(ik.to_vec()),
            info,
            key: None,
            buf: Vec::new(),
            counter: 0,
            failed: None,
        })
    }

    fn poison<T>(&mut self, e: CryptoError) -> Result<T> {
        self.failed = Some(e.clone());
        Err(e)
    }

    pub fn update(&mut self, data: &[u8]) -> Result<Vec<u8>> {
        if let Some(e) = &self.failed {
            return Err(e.clone());
        }
        let mut data = data;
        let mut out = Vec::with_capacity(data.len());
        if self.key.is_none() {
            let take = (RVB1_HEADER_LEN - self.buf.len()).min(data.len());
            self.buf.extend_from_slice(&data[..take]);
            data = &data[take..];
            if self.buf.len() >= 4 && &self.buf[..4] != RVB1_MAGIC {
                return self.poison(CryptoError::new(ErrorCode::Malformed, "not an RVB1 blob"));
            }
            if self.buf.len() < RVB1_HEADER_LEN {
                return Ok(out);
            }
            let key = match blob_key(&self.ik, &self.buf[4..RVB1_HEADER_LEN], &self.info) {
                Ok(k) => k,
                Err(e) => return self.poison(e),
            };
            self.key = Some(key);
            self.buf.clear();
        }
        // Only a segment followed by at least one more byte is known not to be the last. Linear
        // per call: whole segments are opened straight from `data`; only the tail is buffered.
        if !self.buf.is_empty() {
            let take = (SEGMENT - self.buf.len()).min(data.len());
            self.buf.extend_from_slice(&data[..take]);
            data = &data[take..];
            if data.is_empty() {
                return Ok(out);
            }
            let r = self.key.as_ref().expect("set above").decrypt(
                &chunk_nonce(self.counter, false),
                &self.buf,
                &[],
            );
            match r {
                Ok(p) => out.extend(p),
                Err(e) => return self.poison(e),
            }
            self.buf.clear();
            self.counter += 1;
        }
        while data.len() > SEGMENT {
            let r = self.key.as_ref().expect("set above").decrypt(
                &chunk_nonce(self.counter, false),
                &data[..SEGMENT],
                &[],
            );
            match r {
                Ok(p) => out.extend(p),
                Err(e) => return self.poison(e),
            }
            data = &data[SEGMENT..];
            self.counter += 1;
        }
        self.buf.extend_from_slice(data);
        Ok(out)
    }

    /// Verifies and returns the final chunk; fails if the input ended without one.
    pub fn finish(mut self) -> Result<Vec<u8>> {
        if let Some(e) = self.failed.take() {
            return Err(e);
        }
        let Some(key) = self.key.as_ref() else {
            return fail(
                ErrorCode::Malformed,
                if self.buf.len() >= 4 { "RVB1 blob too short" } else { "not an RVB1 blob" },
            );
        };
        if self.counter == 0 && self.buf.len() < TAG_LEN {
            return fail(ErrorCode::Malformed, "RVB1 blob too short");
        }
        if self.buf.len() < TAG_LEN {
            return fail(ErrorCode::Malformed, "final chunk shorter than a tag");
        }
        if self.counter > 0 && self.buf.len() == TAG_LEN {
            return fail(ErrorCode::Malformed, "empty final chunk after a full one");
        }
        key.decrypt(&chunk_nonce(self.counter, true), &self.buf, &[])
    }
}

impl std::fmt::Debug for BlobDecryptor {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("BlobDecryptor").field("chunks", &self.counter).field("key", &"[redacted]").finish()
    }
}

/// An I/O failure or a crypto failure while streaming.
#[derive(Debug)]
pub enum StreamError {
    Io(std::io::Error),
    Crypto(CryptoError),
}

impl std::fmt::Display for StreamError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            StreamError::Io(e) => write!(f, "io: {e}"),
            StreamError::Crypto(e) => write!(f, "{e}"),
        }
    }
}

impl std::error::Error for StreamError {}

impl From<std::io::Error> for StreamError {
    fn from(e: std::io::Error) -> Self {
        StreamError::Io(e)
    }
}

impl From<CryptoError> for StreamError {
    fn from(e: CryptoError) -> Self {
        StreamError::Crypto(e)
    }
}

const IO_BUF: usize = 256 * 1024;

/// Encrypt `reader` into `writer`. Returns the number of ciphertext bytes written.
pub fn encrypt_stream<R: Read, W: Write>(
    vault: &Vault,
    ik: &[u8],
    r: &BlobRef,
    mut reader: R,
    mut writer: W,
) -> std::result::Result<u64, StreamError> {
    let mut e = BlobEncryptor::new(vault, ik, r)?;
    let mut buf = vec![0u8; IO_BUF];
    let mut written = 0u64;
    loop {
        let n = reader.read(&mut buf)?;
        if n == 0 {
            break;
        }
        let out = e.update(&buf[..n])?;
        writer.write_all(&out)?;
        written += out.len() as u64;
    }
    let out = e.finish()?;
    writer.write_all(&out)?;
    writer.flush()?;
    Ok(written + out.len() as u64)
}

/// Decrypt `reader` into `writer`; only verified chunks reach `writer`. Returns the number of
/// plaintext bytes written. On error the caller discards what was written.
pub fn decrypt_stream<R: Read, W: Write>(
    ik: &[u8],
    r: &BlobRef,
    mut reader: R,
    mut writer: W,
) -> std::result::Result<u64, StreamError> {
    let mut d = BlobDecryptor::new(ik, r)?;
    let mut buf = vec![0u8; IO_BUF];
    let mut written = 0u64;
    loop {
        let n = reader.read(&mut buf)?;
        if n == 0 {
            break;
        }
        let out = d.update(&buf[..n])?;
        writer.write_all(&out)?;
        written += out.len() as u64;
    }
    let out = d.finish()?;
    writer.write_all(&out)?;
    writer.flush()?;
    Ok(written + out.len() as u64)
}
