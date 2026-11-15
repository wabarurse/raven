/**
 * Field envelopes (SPEC.md §6): one string that replaces a plaintext field on
 * the wire (`title`, `content`, file `name`, hnote `title`).
 *
 *   "rv1:" + base64url( 0x01 ‖ kid u16be ‖ wrappedIK[60] ‖ nonce[12] ‖ ct ‖ tag[16] )
 *   wrappedIK = AES-256-GCM(VK[kid], IK, aad="raven ik v1|<type>|<itemId>|<kid>")
 *   ct        = AES-256-GCM(IK, utf8(plaintext), aad="raven field v1|<type>|<itemId>|<field>|<kid>")
 */
import { fail } from './errors'
import { concat, fromBase64Url, fromUtf8, toBase64Url, utf8 } from './bytes'
import { aesKey, KEY_LEN, NONCE_LEN, open, seal, TAG_LEN } from './primitives'
import { randomBytes } from './provider'
import { MAX_KID, type Vault } from './keyset'

export const ENVELOPE_PREFIX = 'rv1:'
export const ENVELOPE_VERSION = 0x01
const WRAPPED_IK_LEN = NONCE_LEN + KEY_LEN + TAG_LEN // 60
const HEADER_LEN = 1 + 2 + WRAPPED_IK_LEN + NONCE_LEN // 75
export const MIN_ENVELOPE_BYTES = HEADER_LEN + TAG_LEN // 91 → 122 base64url chars
/** Detection: a field is an envelope iff it matches this (SPEC.md §6.4). */
export const ENVELOPE_RE = /^rv1:[A-Za-z0-9_-]{122,}$/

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

export const isEnvelope = (s: unknown): s is string => typeof s === 'string' && ENVELOPE_RE.test(s)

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

export type SealOptions = {
  /** Default: the vault's active kid. */
  kid?: number
  /** Vectors only: fixed nonces. */
  ikNonce?: Uint8Array
  nonce?: Uint8Array
}

/** Encrypt one field of one item under its item key. */
export async function sealField(vault: Vault, item: ItemRef, field: FieldName, plaintext: string, ik: Uint8Array, opts: SealOptions = {}): Promise<string> {
  const id = checkItem(item, field)
  if (ik.length !== KEY_LEN) fail('invalid_argument', 'item key must be 32 bytes')
  const kid = opts.kid ?? vault.activeKid
  if (!Number.isInteger(kid) || kid < 1 || kid > MAX_KID) fail('invalid_argument', 'kid')
  const wrapped = await seal(vault.key(kid), opts.ikNonce ?? randomBytes(NONCE_LEN), ik, ikAad(item.type, id, kid))
  const body = await seal(await aesKey(ik), opts.nonce ?? randomBytes(NONCE_LEN), utf8(plaintext), fieldAad(item.type, id, field, kid))
  return ENVELOPE_PREFIX + toBase64Url(concat(new Uint8Array([ENVELOPE_VERSION, kid >> 8, kid & 255]), wrapped, body))
}

/** Unwrap only the item key (blobs, share links). */
export async function openItemKey(vault: Vault, item: ItemRef, envelope: string): Promise<{ ik: Uint8Array; kid: number }> {
  const id = checkItem(item)
  const p = parse(envelope)
  const ik = await open(vault.key(p.kid), p.wrappedIk, ikAad(item.type, id, p.kid))
  if (ik.length !== KEY_LEN) fail('malformed', 'item key length')
  return { ik, kid: p.kid }
}

/**
 * Decrypt one field. Throws `decrypt_failed` if the envelope was altered or
 * belongs to another item, type, field or kid. Callers show "can't decrypt"
 * and never treat the string as plaintext (plan §2.4).
 */
export async function openField(vault: Vault, item: ItemRef, field: FieldName, envelope: string): Promise<{ plaintext: string; ik: Uint8Array; kid: number }> {
  const id = checkItem(item, field)
  const p = parse(envelope)
  const { ik } = await openItemKey(vault, item, envelope)
  const pt = await open(await aesKey(ik), concat(p.nonce, p.ctAndTag), fieldAad(item.type, id, field, p.kid))
  return { plaintext: fromUtf8(pt), ik, kid: p.kid }
}

export type FileMeta = { name: string; mime: string; ext: string }

/** File `meta` plaintext: JSON with keys in the order name, mime, ext (SPEC.md §6.3). */
export const encodeFileMeta = (m: FileMeta): string => JSON.stringify({ name: m.name, mime: m.mime, ext: m.ext })

export function decodeFileMeta(s: string): FileMeta {
  let v: unknown
  try {
    v = JSON.parse(s)
  } catch {
    return fail('malformed', 'file meta is not JSON')
  }
  const o = v as Record<string, unknown>
  if (typeof o !== 'object' || o === null || typeof o.name !== 'string' || typeof o.mime !== 'string' || typeof o.ext !== 'string')
    fail('malformed', 'file meta needs string name, mime, ext')
  return { name: o.name, mime: o.mime, ext: o.ext }
}

