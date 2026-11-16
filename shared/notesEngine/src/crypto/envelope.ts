/**
 * Field envelopes (SPEC.md §6): one string that replaces a plaintext field on
 * the wire (`title`, `content`, file `name`, hnote `title`).
 *
 *   "rv1:" + base64url( 0x01 ‖ kid u16be ‖ wrappedIK[60] ‖ nonce[12] ‖ ct ‖ tag[16] )
 *   wrappedIK = AES-256-GCM(VK[kid], IK, aad="raven ik v1|<type>|<itemId>|<kid>")
 *   ct        = AES-256-GCM(IK, utf8(plaintext), aad="raven field v1|<type>|<itemId>|<field>|<kid>")
 */
import { fail } from './errors'
import { concat, equalBytes, fromBase64Url, fromUtf8, toBase64Url, toHex, utf8 } from './bytes'
import { aesKey, KEY_LEN, NONCE_LEN, open, seal, sha256, TAG_LEN } from './primitives'
import { randomBytes } from './provider'
import { MAX_KID, type Vault } from './keyset'
import { parseStrictJson } from './json'

export const ENVELOPE_PREFIX = 'rv1:'
export const ENVELOPE_VERSION = 0x01
const WRAPPED_IK_LEN = NONCE_LEN + KEY_LEN + TAG_LEN // 60
const HEADER_LEN = 1 + 2 + WRAPPED_IK_LEN + NONCE_LEN // 75
export const MIN_ENVELOPE_BYTES = HEADER_LEN + TAG_LEN // 91 → 122 base64url chars

export type ItemType = 'note' | 'file' | 'hnote'
export type FieldName = 'title' | 'content' | 'meta'
/** The fields each item type carries (SPEC.md §6.2). */
export const FIELDS: Record<ItemType, readonly FieldName[]> = { note: ['title', 'content'], file: ['meta'], hnote: ['title'] }
const ID_RE = /^[a-z0-9_-]{1,128}$/

export type ItemRef = { type: ItemType; id: string }

/** Ids are compared ASCII-lower-cased (Postgres returns lower case, Swift's UUID prints upper). */
export function canonicalId(id: string): string {
  const c = id.replace(/[A-Z]/g, (ch) => ch.toLowerCase())
  if (!ID_RE.test(c)) fail('invalid_argument', 'item id must match [a-z0-9_-]{1,128}')
  return c
}

function checkItem(item: ItemRef, field?: FieldName): string {
  const fields = FIELDS[item.type]
  if (!fields) fail('invalid_argument', `item type ${String(item.type)}`)
  if (field !== undefined && !fields.includes(field)) fail('invalid_argument', `${item.type} has no field ${field}`)
  return canonicalId(item.id)
}

export const ikAad = (type: ItemType, id: string, kid: number): Uint8Array => utf8(`raven ik v1|${type}|${id}|${kid}`)
export const fieldAad = (type: ItemType, id: string, field: FieldName, kid: number): Uint8Array =>
  utf8(`raven field v1|${type}|${id}|${field}|${kid}`)

/**
 * Detection (SPEC.md §6.4): anything starting `rv1:` IS an envelope and is
 * only ever opened as one; if it doesn't open it is "can't decrypt", never text.
 */
export const isEnvelope = (s: unknown): s is string => typeof s === 'string' && s.startsWith(ENVELOPE_PREFIX)

/**
 * How to treat a wire value of an encrypted field (§6.4). `strict` is the
 * device's persisted `sawEncrypted` (§5.8): once set, a value that is not an
 * envelope is refused (`plaintext_rejected`) instead of being taken as legacy
 * plaintext, so a server can't inject text the client would show and re-encrypt.
 */
export function classifyField(value: string, opts: { strict: boolean }): 'envelope' | 'plaintext' {
  if (isEnvelope(value)) return 'envelope'
  if (opts.strict) fail('plaintext_rejected', 'a non-envelope value in an encrypted field')
  return 'plaintext'
}

/** A new random item key (one per note, file and handwritten notebook). */
export const newItemKey = (): Uint8Array => randomBytes(KEY_LEN)

type Parsed = { kid: number; wrappedIk: Uint8Array; nonce: Uint8Array; ctAndTag: Uint8Array }

function parse(envelope: string): Parsed {
  if (typeof envelope !== 'string' || !envelope.startsWith(ENVELOPE_PREFIX)) fail('malformed', 'not an rv1 envelope')
  const raw = fromBase64Url(envelope.slice(ENVELOPE_PREFIX.length))
  if (raw.length < 1) fail('malformed', 'empty')
  if (raw[0] !== ENVELOPE_VERSION) fail('unsupported_version', `envelope version ${raw[0]}`)
  if (raw.length < MIN_ENVELOPE_BYTES) fail('malformed', 'envelope too short')
  const kid = (raw[1] << 8) | raw[2]
  if (kid === 0) fail('malformed', 'kid 0')
  return {
    kid,
    wrappedIk: raw.subarray(3, 3 + WRAPPED_IK_LEN),
    nonce: raw.subarray(3 + WRAPPED_IK_LEN, HEADER_LEN),
    ctAndTag: raw.subarray(HEADER_LEN),
  }
}

/** The kid an envelope was sealed under, without decrypting (re-encrypt path: "carries an older kid"). */
export const envelopeKid = (envelope: string): number => parse(envelope).kid

/** Vectors only (`sealFieldWith`): a non-active kid and fixed nonces. Not in the package index. */
export type SealFixed = {
  /** Default: the vault's active kid. Any held, non-retired kid (§6.1); apps never pass it. */
  kid?: number
  ikNonce?: Uint8Array
  nonce?: Uint8Array
}

/**
 * Encrypt one field of one item under its item key, under the active kid.
 * Refuses a retired kid (`retired_kid`) and an item key that was opened from
 * a retired kid or replaced by a re-key (`retired_item_key`, SPEC.md §5.7):
 * such an item can only be re-sealed through `rekeyItem`, which draws a fresh key.
 */
export async function sealField(vault: Vault, item: ItemRef, field: FieldName, plaintext: string, ik: Uint8Array): Promise<string> {
  return sealFieldWith(vault, item, field, plaintext, ik, {})
}

/** @internal vectors only; not in the package index. A fixed nonce in an app would reuse it. */
export async function sealFieldWith(vault: Vault, item: ItemRef, field: FieldName, plaintext: string, ik: Uint8Array, opts: SealFixed): Promise<string> {
  const id = checkItem(item, field)
  if (ik.length !== KEY_LEN) fail('invalid_argument', 'item key must be 32 bytes')
  const kid = opts.kid ?? vault.activeKid
  if (!Number.isInteger(kid) || kid < 1 || kid > MAX_KID) fail('invalid_argument', 'kid')
  const vk = vault.key(kid)
  if (vault.isRetired(kid)) fail('retired_kid', `kid ${kid} was retired by "lost a device"`)
  if (vault.isRetiredItemKey(await itemKeyFingerprint(ik))) fail('retired_item_key', 'this item key predates a lost-device re-key; use rekeyItem')
  const wrapped = await seal(vk, opts.ikNonce ?? randomBytes(NONCE_LEN), ik, ikAad(item.type, id, kid))
  const body = await seal(await aesKey(ik), opts.nonce ?? randomBytes(NONCE_LEN), utf8(plaintext), fieldAad(item.type, id, field, kid))
  return ENVELOPE_PREFIX + toBase64Url(concat(new Uint8Array([ENVELOPE_VERSION, kid >> 8, kid & 255]), wrapped, body))
}

/**
 * Unwrap only the item key (blobs, share links). `mustRekey` is true when the
 * envelope is under a retired kid: the key is then remembered by the vault as
 * retired, and `sealField` refuses it (SPEC.md §5.7). That covers both an item
 * the re-key hasn't reached yet and a server replaying an old envelope.
 */
export async function openItemKey(vault: Vault, item: ItemRef, envelope: string): Promise<{ ik: Uint8Array; kid: number; mustRekey: boolean }> {
  const id = checkItem(item)
  const p = parse(envelope)
  const ik = await open(vault.key(p.kid), p.wrappedIk, ikAad(item.type, id, p.kid))
  if (ik.length !== KEY_LEN) fail('malformed', 'item key length')
  const fp = await itemKeyFingerprint(ik)
  if (vault.isRetired(p.kid)) vault.markRetiredItemKey(fp)
  return { ik, kid: p.kid, mustRekey: vault.isRetiredItemKey(fp) }
}

/**
 * Decrypt one field. Throws `decrypt_failed` if the envelope was altered or
 * belongs to another item, type, field or kid. Callers show "can't decrypt"
 * and never treat the string as plaintext (plan §2.4). `mustRekey`: see `openItemKey`.
 */
export async function openField(
  vault: Vault,
  item: ItemRef,
  field: FieldName,
  envelope: string,
): Promise<{ plaintext: string; ik: Uint8Array; kid: number; mustRekey: boolean }> {
  const id = checkItem(item, field)
  const p = parse(envelope)
  const { ik, mustRekey } = await openItemKey(vault, item, envelope)
  const pt = await open(await aesKey(ik), concat(p.nonce, p.ctAndTag), fieldAad(item.type, id, field, p.kid))
  return { plaintext: fromUtf8(pt), ik, kid: p.kid, mustRekey }
}

export type FileMeta = { name: string; mime: string; ext: string }

/** File `meta` plaintext: JSON with keys in the order name, mime, ext (SPEC.md §6.3). */
export const encodeFileMeta = (m: FileMeta): string => JSON.stringify({ name: m.name, mime: m.mime, ext: m.ext })

export function decodeFileMeta(s: string): FileMeta {
  const v = parseStrictJson(s, 'malformed') // §1: duplicate members (e.g. two "name"s) → malformed
  const o = v as Record<string, unknown>
  if (typeof o !== 'object' || o === null || typeof o.name !== 'string' || typeof o.mime !== 'string' || typeof o.ext !== 'string')
    fail('malformed', 'file meta needs string name, mime, ext')
  return { name: o.name, mime: o.mime, ext: o.ext }
}


/**
 * Read an encrypted field from the wire (§6.4): opens envelopes, passes legacy
 * plaintext through only while not `strict`. `encrypted` tells the caller
 * whether the value needs re-encrypting by the migrator.
 */
export async function readField(
  vault: Vault,
  item: ItemRef,
  field: FieldName,
  value: string,
  opts: { strict: boolean },
): Promise<{ plaintext: string; encrypted: boolean }> {
  if (classifyField(value, opts) === 'plaintext') return { plaintext: value, encrypted: false }
  return { plaintext: (await openField(vault, item, field, value)).plaintext, encrypted: true }
}

/**
 * "Lost a device", item step (SPEC.md §5.7): open every field of one item
 * (any kid, retired included), require that they all carry the SAME item key
 * (`item_key_mismatch` otherwise), then seal them all again under the active
 * kid with a NEW item key. The old key is remembered as retired, so nothing
 * can seal with it afterwards. Blobs follow with `rekeyBlob` only after these
 * fields are stored durably (see rekey.ts).
 */
export async function rekeyItem(
  vault: Vault,
  item: ItemRef,
  envelopes: Partial<Record<FieldName, string>>,
): Promise<{ oldIk: Uint8Array; newIk: Uint8Array; envelopes: Partial<Record<FieldName, string>> }> {
  return rekeyItemWith(vault, item, envelopes, {})
}

/** Vectors only (`rekeyItemWith`, `prepareItemWith`). */
export type RekeyItemFixed = { newIk?: Uint8Array; nonces?: Partial<Record<FieldName, { ikNonce: Uint8Array; nonce: Uint8Array }>> }

/** @internal vectors only; not in the package index. */
export async function rekeyItemWith(
  vault: Vault,
  item: ItemRef,
  envelopes: Partial<Record<FieldName, string>>,
  opts: RekeyItemFixed,
): Promise<{ oldIk: Uint8Array; newIk: Uint8Array; envelopes: Partial<Record<FieldName, string>> }> {
  const entries = Object.entries(envelopes) as [FieldName, string][]
  if (entries.length === 0) fail('invalid_argument', 'no fields to re-key')
  const opened: [FieldName, string][] = []
  let oldIk: Uint8Array | null = null
  for (const [field, env] of entries) {
    const r = await openField(vault, item, field, env)
    if (oldIk && !equalBytes(oldIk, r.ik)) fail('item_key_mismatch', `${item.type} ${item.id}: fields carry different item keys`)
    oldIk ??= r.ik
    opened.push([field, r.plaintext])
  }
  const newIk = opts.newIk ?? newItemKey()
  if (equalBytes(newIk, oldIk!)) fail('invalid_argument', 'the new item key must differ from the old one')
  vault.markRetiredItemKey(await itemKeyFingerprint(oldIk!))
  const out: Partial<Record<FieldName, string>> = {}
  for (const [field, plaintext] of opened) out[field] = await sealFieldWith(vault, item, field, plaintext, newIk, opts.nonces?.[field] ?? {})
  return { oldIk: oldIk!, newIk, envelopes: out }
}

/** SPEC.md §5.7: SHA-256("raven ik fp v1|" ‖ IK), hex. Identifies an item key in the re-key ledger without storing it. */
export async function itemKeyFingerprint(ik: Uint8Array): Promise<string> {
  return toHex(await sha256(concat(utf8('raven ik fp v1|'), ik)))
}
