/**
 * `RVB1` blobs (SPEC.md §7): files, drawings, previews, page backgrounds and
 * page photos. A STREAM construction (Hoang–Reyhanitabar–Rogaway–Vizár, as in
 * age) over AES-256-GCM: fixed 1 MiB plaintext chunks, nonce = 88-bit
 * big-endian chunk counter ‖ last-chunk flag, so truncation, reordering and
 * dropping the end all fail authentication.
 *
 *   "RVB1" ‖ salt[32] ‖ chunk₀ ‖ … ‖ chunkₙ
 *   blobKey = HKDF-SHA256(ikm=IK, salt, info="raven blob v1|<type>|<itemId>|<blobId>|<kind>", 32)
 *   chunkᵢ  = AES-256-GCM(blobKey, nonce=u88be(i) ‖ last, plain[i·2²⁰ … ], aad="")
 *
 * This TypeScript version works on whole buffers (the vectors, the share page).
 * The apps move blob bytes natively and stream (Rust `blobs.rs`, Swift) in E2+.
 */
import { fail } from './errors'
import { concat, utf8 } from './bytes'
import { aesKey, gcmDecrypt, gcmEncrypt, hkdf, KEY_LEN, NONCE_LEN, TAG_LEN } from './primitives'
import { randomBytes } from './provider'
import { canonicalId, itemKeyFingerprint, type ItemType } from './envelope'
import type { Vault } from './keyset'

export const RVB1_MAGIC = utf8('RVB1')
export const BLOB_SALT_LEN = 32
export const RVB1_HEADER_LEN = RVB1_MAGIC.length + BLOB_SALT_LEN // 36
export const CHUNK_SIZE = 1 << 20 // 1 MiB of plaintext
const SEGMENT = CHUNK_SIZE + TAG_LEN

export type BlobKind = 'original' | 'drawing' | 'preview' | 'background' | 'image'
const KINDS: readonly BlobKind[] = ['original', 'drawing', 'preview', 'background', 'image']
/** Which item a blob belongs to. Files: itemId = blobId = file id. Hnote pages: itemId = notebook, blobId = page (or image) id. */
export type BlobRef = { type: Exclude<ItemType, 'note'>; itemId: string; blobId: string; kind: BlobKind }

export const isRvb1 = (b: Uint8Array): boolean => b.length >= 4 && RVB1_MAGIC.every((x, i) => b[i] === x)

export function blobInfo(ref: BlobRef): Uint8Array {
  // Only files and handwritten notebooks own blobs (SPEC.md §7.1); notes don't.
  if (ref.type !== 'file' && ref.type !== 'hnote') fail('invalid_argument', 'blob type must be file or hnote')
  if (!KINDS.includes(ref.kind)) fail('invalid_argument', 'blob kind')
  return utf8(`raven blob v1|${ref.type}|${canonicalId(ref.itemId)}|${canonicalId(ref.blobId)}|${ref.kind}`)
}

export function chunkNonce(i: number, last: boolean): Uint8Array {
  const n = new Uint8Array(NONCE_LEN)
  // counters fit in 53 bits here; bytes 0..3 stay zero
  let v = i
  for (let b = 10; b >= 0 && v > 0; b--) {
    n[b] = v % 256
    v = Math.floor(v / 256)
  }
  n[11] = last ? 1 : 0
  return n
}

async function blobKey(ik: Uint8Array, salt: Uint8Array, ref: BlobRef): Promise<CryptoKey> {
  if (ik.length !== KEY_LEN) fail('invalid_argument', 'item key must be 32 bytes')
  return aesKey(await hkdf(ik, salt, blobInfo(ref), KEY_LEN))
}

/**
 * Encrypt a blob under its item's key. Goes through the vault like `sealField`
 * so a retired item key (SPEC.md §5.7.1) is refused with `retired_item_key`.
 */
export async function encryptBlob(vault: Vault, ik: Uint8Array, ref: BlobRef, plain: Uint8Array): Promise<Uint8Array> {
  return encryptBlobWith(vault, ik, ref, plain, {})
}

/** @internal vectors only (fixed salt); not in the package index. */
export async function encryptBlobWith(vault: Vault, ik: Uint8Array, ref: BlobRef, plain: Uint8Array, opts: { salt?: Uint8Array }): Promise<Uint8Array> {
  blobInfo(ref)
  if (ik.length !== KEY_LEN) fail('invalid_argument', 'item key must be 32 bytes')
  if (vault.isRetiredItemKey(await itemKeyFingerprint(ik))) fail('retired_item_key', 'this item key predates a lost-device re-key')
  const salt = opts.salt ?? randomBytes(BLOB_SALT_LEN)
  if (salt.length !== BLOB_SALT_LEN) fail('invalid_argument', 'blob salt must be 32 bytes')
  const key = await blobKey(ik, salt, ref)
  const n = Math.max(1, Math.ceil(plain.length / CHUNK_SIZE))
  const parts: Uint8Array[] = [RVB1_MAGIC, salt]
  for (let i = 0; i < n; i++) {
    const chunk = plain.subarray(i * CHUNK_SIZE, Math.min(plain.length, (i + 1) * CHUNK_SIZE))
    parts.push(await gcmEncrypt(key, chunkNonce(i, i === n - 1), chunk, new Uint8Array(0)))
  }
  return concat(...parts)
}

/**
 * Structural checks first (`malformed`), then each chunk's tag (`decrypt_failed`),
 * in the order SPEC.md §7.2 lists.
 */
export async function decryptBlob(ik: Uint8Array, ref: BlobRef, data: Uint8Array): Promise<Uint8Array> {
  blobInfo(ref) // arguments first (invalid_argument), like every other decoder
  if (ik.length !== KEY_LEN) fail('invalid_argument', 'item key must be 32 bytes')
  if (!isRvb1(data)) fail('malformed', 'not an RVB1 blob')
  if (data.length < RVB1_HEADER_LEN + TAG_LEN) fail('malformed', 'RVB1 blob too short')
  const body = data.length - RVB1_HEADER_LEN
  const n = Math.ceil(body / SEGMENT)
  const lastLen = body - (n - 1) * SEGMENT
  if (lastLen < TAG_LEN) fail('malformed', 'final chunk shorter than a tag')
  if (n > 1 && lastLen === TAG_LEN) fail('malformed', 'empty final chunk after a full one')
  const key = await blobKey(ik, data.subarray(4, RVB1_HEADER_LEN), ref)
  const out = new Uint8Array(body - n * TAG_LEN)
  for (let i = 0; i < n; i++) {
    const start = RVB1_HEADER_LEN + i * SEGMENT
    const seg = data.subarray(start, Math.min(data.length, start + SEGMENT))
    out.set(await gcmDecrypt(key, chunkNonce(i, i === n - 1), seg, new Uint8Array(0)), i * CHUNK_SIZE)
  }
  return out
}

/**
 * "Lost a device", blob step (SPEC.md §7.3): decrypt under the old item key,
 * encrypt under the new one with a fresh salt. Whole-buffer here; the apps
 * stream it natively.
 */
export async function rekeyBlob(vault: Vault, oldIk: Uint8Array, newIk: Uint8Array, ref: BlobRef, data: Uint8Array): Promise<Uint8Array> {
  return rekeyBlobWith(vault, oldIk, newIk, ref, data, {})
}

/** @internal vectors only (fixed salt); not in the package index. */
export async function rekeyBlobWith(vault: Vault, oldIk: Uint8Array, newIk: Uint8Array, ref: BlobRef, data: Uint8Array, opts: { salt?: Uint8Array }): Promise<Uint8Array> {
  return encryptBlobWith(vault, newIk, ref, await decryptBlob(oldIk, ref, data), opts)
}

/** How many leading bytes `checkBlobKey` needs: the header plus the first chunk (or the whole blob if shorter). */
export const blobKeyCheckLength = (totalLength: number): number => Math.min(totalLength, RVB1_HEADER_LEN + SEGMENT)

/**
 * SPEC.md §7.4: does this blob open under `ik`? Authenticates only the first
 * chunk, from the blob's first `blobKeyCheckLength(totalLength)` bytes, so a
 * step-5 check over many large blobs stays cheap. Structural errors are
 * `malformed`, a wrong key (or a tampered first chunk) `decrypt_failed`.
 */
export async function checkBlobKey(ik: Uint8Array, ref: BlobRef, head: Uint8Array, totalLength: number): Promise<void> {
  blobInfo(ref)
  if (ik.length !== KEY_LEN) fail('invalid_argument', 'item key must be 32 bytes')
  if (!Number.isInteger(totalLength) || head.length !== blobKeyCheckLength(totalLength)) fail('invalid_argument', 'head must be blobKeyCheckLength(totalLength) bytes')
  if (totalLength <= RVB1_HEADER_LEN + SEGMENT) {
    await decryptBlob(ik, ref, head)
    return
  }
  if (!isRvb1(head)) fail('malformed', 'not an RVB1 blob')
  const body = totalLength - RVB1_HEADER_LEN
  const n = Math.ceil(body / SEGMENT)
  const lastLen = body - (n - 1) * SEGMENT
  if (lastLen < TAG_LEN || lastLen === TAG_LEN) fail('malformed', 'bad final chunk length')
  const key = await blobKey(ik, head.subarray(4, RVB1_HEADER_LEN), ref)
  await gcmDecrypt(key, chunkNonce(0, false), head.subarray(RVB1_HEADER_LEN), new Uint8Array(0))
}
