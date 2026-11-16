#!/usr/bin/env node
// Writes shared/crypto/vectors/*.json from fixed inputs.
//
// This is a SECOND implementation of SPEC.md, written from the spec against
// node:crypto (OpenSSL) and Buffer. It shares no code with the WebCrypto one
// in shared/notesEngine/src/crypto: its own base64 strictness check, UTF-8
// check, whitespace trimming, Secret Key codec, percent codec, URL rule,
// keyset validation, envelope and blob decoders. The one shared dependency is
// Unicode NFKD (String.prototype.normalize, ICU); the password vectors are
// also checked against Python's unicodedata (see SPEC.md §10).
//
// Every negative vector's `error` is COMPUTED here by running this
// implementation's decoder; the label written next to it is only an
// expectation, and generation fails if the two disagree.
//
//   node shared/crypto/vectors/generate.mjs           # rewrite the files
//   node shared/crypto/vectors/generate.mjs --check   # exit 1 if a file would change
import { createCipheriv, createDecipheriv, createHash, hkdfSync, pbkdf2Sync } from 'node:crypto'
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const DIR = dirname(fileURLToPath(import.meta.url))
const ITER = 650000
const MIN_ITER = 650000
const MAX_ITER = 10000000
const MiB = 1048576

// ---- errors -------------------------------------------------------------------
class VErr extends Error {
  constructor(code) {
    super(code)
    this.code = code
  }
}
const err = (code) => {
  throw new VErr(code)
}
/** Run `fn`, return the error code it throws; fail generation if it differs from `expected`. */
function computeError(expected, fn) {
  let got = 'no error'
  try {
    fn()
  } catch (e) {
    if (!(e instanceof VErr)) throw e
    got = e.code
  }
  if (got !== expected) throw new Error(`generator: expected ${expected}, computed ${got}`)
  return got
}

// ---- bytes ----------------------------------------------------------------------
const hex = (b) => Buffer.from(b).toString('hex')
const unhex = (h) => Buffer.from(h, 'hex')
const sha = (b) => createHash('sha256').update(b).digest()
const b64 = (b) => Buffer.from(b).toString('base64')
const b64url = (b) => Buffer.from(b).toString('base64url')
/** SPEC §1 strict decode: alphabet, length, and canonical (re-encoding must reproduce the input). */
function strictB64(s, url, code) {
  if (typeof s !== 'string') err(code)
  const alpha = url ? 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_' : 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  let body = s
  if (!url) {
    if (s.length % 4 !== 0) err(code)
    body = s.replace(/={1,2}$/, '')
  } else if (s.length % 4 === 1) err(code)
  for (const ch of body) if (!alpha.includes(ch)) err(code)
  const out = Buffer.from(body, url ? 'base64url' : 'base64')
  if ((url ? b64url(out) : b64(out)) !== s) err(code)
  return out
}
/** Strict UTF-8: Buffer replaces bad sequences with U+FFFD, so a lossless round trip proves validity. */
function strictUtf8(buf) {
  const s = buf.toString('utf8')
  if (!Buffer.from(s, 'utf8').equals(buf)) err('malformed')
  return s
}
/** Deterministic "random" bytes for a label: SHA-256("raven vector|label|i") blocks. */
function fixed(label, n) {
  const out = []
  let have = 0
  for (let i = 0; have < n; i++) {
    const blk = sha(`raven vector|${label}|${i}`)
    out.push(blk)
    have += blk.length
  }
  return Buffer.concat(out).subarray(0, n)
}
const hkdf = (ikm, salt, info, n) => Buffer.from(hkdfSync('sha256', ikm, salt, Buffer.from(info, 'utf8'), n))
function gcmSeal(key, nonce, pt, aad) {
  const c = createCipheriv('aes-256-gcm', key, nonce, { authTagLength: 16 })
  c.setAAD(Buffer.from(aad))
  return Buffer.concat([c.update(pt), c.final(), c.getAuthTag()])
}
function gcmOpen(key, nonce, ctTag, aad) {
  if (ctTag.length < 16) err('malformed')
  const d = createDecipheriv('aes-256-gcm', key, nonce, { authTagLength: 16 })
  d.setAAD(Buffer.from(aad))
  d.setAuthTag(ctTag.subarray(ctTag.length - 16))
  try {
    return Buffer.concat([d.update(ctTag.subarray(0, ctTag.length - 16)), d.final()])
  } catch {
    return err('decrypt_failed')
  }
}
const box = (key, nonce, pt, aad) => Buffer.concat([nonce, gcmSeal(key, nonce, pt, aad)])
const unbox = (key, b, aad) => gcmOpen(key, b.subarray(0, 12), b.subarray(12), aad)
const pattern = (n) => {
  const b = Buffer.alloc(n)
  for (let j = 0; j < n; j++) b[j] = j % 251
  return b
}

// ---- §1 strict JSON: tokens first, then a builder that refuses duplicate member names ----
function strictJson(text, code) {
  const re = /(?:([{}\[\],:])|("(?:[^"\\\u0000-\u001f]|\\["\\/bfnrt]|\\u[0-9a-fA-F]{4})*")|(-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?)|(true|false|null))/y
  const toks = []
  let pos = 0
  while (true) {
    const ws = /[ \t\n\r]*/y
    ws.lastIndex = pos
    ws.exec(text)
    pos = ws.lastIndex
    if (pos === text.length) break
    re.lastIndex = pos
    const m = re.exec(text)
    if (!m) err(code)
    let tok
    if (m[1]) tok = { p: m[1] }
    else if (m[2]) {
      const str = JSON.parse(m[2])
      if (!str.isWellFormed()) err(code) // §1: lone surrogate escape
      tok = { s: str }
    } else if (m[3]) tok = { n: /[.eE]/.test(m[3]) ? { nonIntegerLiteral: m[3] } : Number(m[3]) } // §1: never an integer
    else tok = { l: JSON.parse(m[4]) }
    toks.push(tok)
    pos = re.lastIndex
  }
  let k = 0
  const next = () => toks[k++] ?? err(code)
  const build = () => {
    const t = next()
    if ('s' in t) return t.s
    if ('n' in t) return t.n
    if ('l' in t) return t.l
    if (t.p === '[') {
      const out = []
      if (toks[k]?.p === ']') return k++, out
      for (;;) {
        out.push(build())
        const d = next().p
        if (d === ']') return out
        if (d !== ',') err(code)
      }
    }
    if (t.p === '{') {
      const m = new Map()
      if (toks[k]?.p === '}') return k++, {}
      for (;;) {
        const key = next()
        if (!('s' in key)) err(code)
        if (m.has(key.s)) err(code) // duplicate member name (after unescaping)
        if (next().p !== ':') err(code)
        m.set(key.s, build())
        const d = next().p
        if (d === '}') return Object.fromEntries(m)
        if (d !== ',') err(code)
      }
    }
    return err(code)
  }
  const v = build()
  if (k !== toks.length) err(code)
  return v
}

// ---- §2.1 password --------------------------------------------------------------
// Unicode White_Space, typed from the list in SPEC §2.1.
const WHITE_SPACE = new Set([9, 10, 11, 12, 13, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196, 8197, 8198, 8199, 8200, 8201, 8202, 8232, 8233, 8239, 8287, 12288])
function trimWs(s) {
  const cps = Array.from(s, (c) => c.codePointAt(0))
  while (cps.length && WHITE_SPACE.has(cps[0])) cps.shift()
  while (cps.length && WHITE_SPACE.has(cps[cps.length - 1])) cps.pop()
  return String.fromCodePoint(...cps)
}
function prep(pw) {
  // §2.1 step 0: unassigned (Cn) or surrogate (Cs) code points are refused
  for (const ch of pw) if (/^[\p{Cn}\p{Cs}]$/u.test(ch)) err('bad_password')
  const p = trimWs(pw).normalize('NFKD')
  if (p === '') err('bad_password')
  return Buffer.from(p, 'utf8')
}

// ---- §3 Secret Key ----------------------------------------------------------------
const CK = '0123456789ABCDEFGHJKMNPQRSTVWXYZ'
function b32(bytes) {
  let bits = ''
  for (const x of bytes) bits += x.toString(2).padStart(8, '0')
  while (bits.length % 5) bits += '0'
  let s = ''
  for (let i = 0; i < bits.length; i += 5) s += CK[parseInt(bits.slice(i, i + 5), 2)]
  return s
}
function checksum(acct, data) {
  let bits = ''
  for (const x of sha(Buffer.from('R1' + acct + data, 'ascii')).subarray(0, 4)) bits += x.toString(2).padStart(8, '0')
  let s = ''
  for (let i = 0; i < 25; i += 5) s += CK[parseInt(bits.slice(i, i + 5), 2)]
  return s
}
const group = (acct, tail) => ['R1', acct, tail.slice(0, 6), tail.slice(6, 11), tail.slice(11, 16), tail.slice(16, 21), tail.slice(21, 26), tail.slice(26, 31)].join('-')
const formatSk = (acct, bytes) => group(acct, b32(bytes) + checksum(acct, b32(bytes)))
const asciiUpper = (ch) => (ch >= 'a' && ch <= 'z' ? String.fromCharCode(ch.charCodeAt(0) - 32) : ch)
function parseSk(input) {
  const chars = Array.from(input).filter((c) => c !== '-' && !WHITE_SPACE.has(c.codePointAt(0)))
  if (chars.length < 2) err('bad_secret_key')
  const v0 = asciiUpper(chars[0])
  if (v0 !== 'R' || !/^[0-9]$/.test(chars[1])) err('bad_secret_key')
  if (chars[1] !== '1') err('unsupported_version')
  const rest = chars.slice(2)
  if (rest.length !== 37) err('bad_secret_key')
  let canon = ''
  for (const c of rest) {
    let u = asciiUpper(c)
    if (u === 'O') u = '0'
    if (u === 'I' || u === 'L') u = '1'
    if (!CK.includes(u)) err('bad_secret_key')
    canon += u
  }
  const acct = canon.slice(0, 6)
  const data = canon.slice(6, 32)
  if (CK.indexOf(data[25]) % 4 !== 0) err('bad_secret_key')
  if (checksum(acct, data) !== canon.slice(32)) err('bad_secret_key')
  let bits = ''
  for (const c of data) bits += CK.indexOf(c).toString(2).padStart(5, '0')
  const bytes = Buffer.alloc(16)
  for (let i = 0; i < 16; i++) bytes[i] = parseInt(bits.slice(i * 8, i * 8 + 8), 2)
  return { acct, bytes }
}

// ---- §4 2SKD ----------------------------------------------------------------------
function derive(pw, acct, skBytes, salt, iterations) {
  const prepared = prep(pw)
  const pSalt = hkdf(salt, Buffer.from(acct, 'ascii'), 'raven 2skd v1 salt', 32)
  const p = pbkdf2Sync(prepared, pSalt, iterations, 32, 'sha256')
  const s = hkdf(skBytes, Buffer.from(acct, 'ascii'), 'raven 2skd v1 secret key', 32)
  const auk = Buffer.alloc(32)
  for (let i = 0; i < 32; i++) auk[i] = p[i] ^ s[i]
  return { prepared, pSalt, p, s, auk }
}

// ---- §5 keyset ----------------------------------------------------------------------
const wrapAad = (acct, kid) => `raven keyset v1|2skd|${acct}|${kid}`
const isInt = (v) => typeof v === 'number' && Number.isInteger(v)
const isPlainObj = (v) => v !== null && typeof v === 'object' && !Array.isArray(v)
function validateKeyset(ks) {
  if (!isPlainObj(ks) || !isInt(ks.format)) err('bad_keyset')
  if (ks.format !== 1) err('unsupported_version')
  if (typeof ks.accountId !== 'string' || ks.accountId.length !== 6 || [...ks.accountId].some((c) => !CK.includes(c))) err('bad_keyset')
  const m = isPlainObj(ks.unlock) ? ks.unlock['2skd'] : undefined
  if (!isPlainObj(m) || !isPlainObj(m.kdf)) err('bad_keyset')
  if (typeof m.kdf.alg !== 'string') err('bad_keyset')
  if (m.kdf.alg !== 'pbkdf2-sha256') err('unsupported_kdf')
  if (!isInt(m.kdf.iterations) || m.kdf.iterations < MIN_ITER || m.kdf.iterations > MAX_ITER) err('bad_keyset')
  if (strictB64(m.kdf.salt, false, 'bad_keyset').length !== 16) err('bad_keyset')
  if (!Array.isArray(ks.vaultKeys) || ks.vaultKeys.length === 0) err('bad_keyset')
  const kids = []
  const retired = []
  for (const e of ks.vaultKeys) {
    if (!isPlainObj(e) || !isInt(e.kid) || e.kid < 1 || e.kid > 65535 || kids.includes(e.kid)) err('bad_keyset')
    kids.push(e.kid)
    if (typeof e.createdAt !== 'string') err('bad_keyset')
    if ('retired' in e && typeof e.retired !== 'boolean') err('bad_keyset')
    if (e.retired === true) retired.push(e.kid)
    if (!isPlainObj(e.wrapped) || strictB64(e.wrapped['2skd'], false, 'bad_keyset').length !== 60) err('bad_keyset')
  }
  if (!isInt(ks.activeKid) || !kids.includes(ks.activeKid) || retired.includes(ks.activeKid)) err('bad_keyset')
  if (!['plaintext', 'migrating', 'encrypted'].includes(ks.state)) err('bad_keyset')
  if (!isInt(ks.minClient) || ks.minClient < 1) err('bad_keyset')
  if (!isInt(ks.revision) || ks.revision < 0) err('bad_keyset')
}
function checkProgress(ks, progress) {
  if (!progress) return
  if (ks.activeKid < progress.highest_active_kid) err('keyset_rollback')
  if (progress.saw_encrypted && ks.state !== 'encrypted') err('keyset_rollback')
  if (progress.retired_kids.includes(ks.activeKid)) err('keyset_rollback')
}
const sortedSet = (xs) => [...new Set(xs)].sort((a, b) => a - b)
/** §5.8: kids this device treats as retired = keyset flags ∪ every kid it ever saw retired. */
const effectiveRetired = (ks, progress) => sortedSet([...ks.vaultKeys.filter((e) => e.retired === true).map((e) => e.kid), ...(progress?.retired_kids ?? [])])
function unlock(ksIn, pw, skString, progress) {
  const ks = typeof ksIn === 'string' ? strictJson(ksIn, 'bad_keyset') : ksIn
  validateKeyset(ks)
  checkProgress(ks, progress)
  const sk = parseSk(skString)
  if (sk.acct !== ks.accountId) err('wrong_account')
  const kdf = ks.unlock['2skd'].kdf
  const { auk } = derive(pw, ks.accountId, sk.bytes, Buffer.from(kdf.salt, 'base64'), kdf.iterations)
  const keys = {}
  for (const e of ks.vaultKeys) {
    let vk
    try {
      vk = unbox(auk, Buffer.from(e.wrapped['2skd'], 'base64'), wrapAad(ks.accountId, e.kid))
    } catch (x) {
      if (x instanceof VErr && x.code === 'decrypt_failed') err('unlock_failed')
      throw x
    }
    if (vk.length !== 32) err('bad_keyset')
    keys[e.kid] = vk
  }
  return keys
}
function assertWritable(ks) {
  validateKeyset(ks)
  for (const k of Object.keys(ks.unlock)) if (k !== '2skd') err('unknown_unlock_method')
  for (const e of ks.vaultKeys) for (const k of Object.keys(e.wrapped)) if (k !== '2skd') err('unknown_unlock_method')
}

// ---- §6 envelopes --------------------------------------------------------------------
const FIELDS = { note: ['title', 'content'], file: ['meta'], hnote: ['title'] }
function canonId(id) {
  let out = ''
  for (const ch of id) out += ch >= 'A' && ch <= 'Z' ? String.fromCharCode(ch.charCodeAt(0) + 32) : ch
  if (out.length < 1 || out.length > 128) err('invalid_argument')
  for (const ch of out) if (!('abcdefghijklmnopqrstuvwxyz0123456789_-'.includes(ch))) err('invalid_argument')
  return out
}
function checkArgs(type, id, field) {
  if (!Object.hasOwn(FIELDS, type)) err('invalid_argument')
  if (field !== undefined && !FIELDS[type].includes(field)) err('invalid_argument')
  return canonId(id)
}
/** §5.7 item-key fingerprint: SHA-256("raven ik fp v1|" ‖ IK), hex. */
const fpIk = (ik) => hex(sha(Buffer.concat([Buffer.from('raven ik fp v1|', 'ascii'), ik])))
/** The vault remembers item keys opened from a retired kid (or replaced by a re-key); they never seal again. */
function retireIk(vault, ik) {
  vault.retiredIks ??= new Set()
  vault.retiredIks.add(fpIk(ik))
}
/** Seal raw plaintext bytes (so a vector can carry invalid UTF-8). */
function sealBytes(vault, type, rawId, field, kid, ik, ikNonce, nonce, ptBytes) {
  const id = checkArgs(type, rawId, field)
  if (!vault.keys[kid]) err('unknown_kid')
  if ((vault.retired ?? []).includes(kid)) err('retired_kid')
  if (vault.retiredIks?.has(fpIk(ik))) err('retired_item_key')
  const wrapped = box(vault.keys[kid], ikNonce, ik, `raven ik v1|${type}|${id}|${kid}`)
  const body = box(ik, nonce, ptBytes, `raven field v1|${type}|${id}|${field}|${kid}`)
  return 'rv1:' + b64url(Buffer.concat([Buffer.from([1, kid >> 8, kid & 255]), wrapped, body]))
}
const seal = (vault, type, id, field, kid, ik, ikNonce, nonce, text) => sealBytes(vault, type, id, field, kid, ik, ikNonce, nonce, Buffer.from(text, 'utf8'))
function openEnv(vault, type, rawId, field, env) {
  const id = checkArgs(type, rawId, field)
  if (typeof env !== 'string' || env.slice(0, 4) !== 'rv1:') err('malformed')
  const raw = strictB64(env.slice(4), true, 'malformed')
  if (raw.length === 0) err('malformed')
  if (raw[0] !== 1) err('unsupported_version')
  if (raw.length < 91) err('malformed')
  const kid = raw.readUInt16BE(1)
  if (kid === 0) err('malformed')
  if (!vault.keys[kid]) err('unknown_kid')
  const ik = unbox(vault.keys[kid], raw.subarray(3, 63), `raven ik v1|${type}|${id}|${kid}`)
  if ((vault.retired ?? []).includes(kid)) retireIk(vault, ik)
  const pt = gcmOpen(ik, raw.subarray(63, 75), raw.subarray(75), `raven field v1|${type}|${id}|${field}|${kid}`)
  return { text: strictUtf8(pt), ik, kid, mustRekey: !!vault.retiredIks?.has(fpIk(ik)) }
}
/** §5.7 item step: all fields must share one item key; reseal under the active kid with `newIk`. */
function rekeyItemG(vault, activeKid, type, id, envelopes, newIk, nonces) {
  const opened = []
  let oldIk = null
  for (const [field, env] of Object.entries(envelopes)) {
    const o = openEnv(vault, type, id, field, env)
    if (oldIk && !oldIk.equals(o.ik)) err('item_key_mismatch')
    oldIk ??= o.ik
    opened.push([field, o.text])
  }
  retireIk(vault, oldIk)
  const out = {}
  for (const [field, text] of opened) out[field] = seal(vault, type, id, field, activeKid, newIk, unhex(nonces[field].ik_nonce_hex), unhex(nonces[field].nonce_hex), text)
  return { oldIk, out }
}
function classify(value, strict) {
  if (value.startsWith('rv1:')) return 'envelope'
  if (strict) err('plaintext_rejected')
  return 'plaintext'
}
const decodeEnv = (e) => Buffer.from(e.slice(4), 'base64url')
const encodeEnv = (b) => 'rv1:' + b64url(b)

// ---- §7 RVB1 ---------------------------------------------------------------------------
const SEG = MiB + 16
function chunkNonce(i, last) {
  const n = Buffer.alloc(12)
  n.writeUIntBE(i, 5, 6) // counter fits in 48 bits here; bytes 0..4 stay zero
  n[11] = last ? 1 : 0
  return n
}
function blobInfo(ref) {
  if (ref.type !== 'file' && ref.type !== 'hnote') err('invalid_argument')
  if (!['original', 'drawing', 'preview', 'background', 'image'].includes(ref.kind)) err('invalid_argument')
  return `raven blob v1|${ref.type}|${canonId(ref.itemId)}|${canonId(ref.blobId)}|${ref.kind}`
}
function rvb1(ik, ref, salt, plain, { forceLastFlag } = {}) {
  const key = hkdf(ik, salt, blobInfo(ref), 32)
  const n = Math.max(1, Math.ceil(plain.length / MiB))
  const parts = [Buffer.from('RVB1', 'ascii'), salt]
  for (let i = 0; i < n; i++) {
    const last = i === n - 1 ? (forceLastFlag ?? true) : false
    parts.push(gcmSeal(key, chunkNonce(i, last), plain.subarray(i * MiB, (i + 1) * MiB), Buffer.alloc(0)))
  }
  return Buffer.concat(parts)
}
function unrvb1(ik, ref, data) {
  const info = blobInfo(ref)
  if (data.length < 4 || data.subarray(0, 4).toString('latin1') !== 'RVB1') err('malformed')
  if (data.length < 52) err('malformed')
  const body = data.length - 36
  const n = Math.ceil(body / SEG)
  const lastLen = body - (n - 1) * SEG
  if (lastLen < 16) err('malformed')
  if (n > 1 && lastLen === 16) err('malformed')
  const key = hkdf(ik, data.subarray(4, 36), info, 32)
  const out = []
  for (let i = 0; i < n; i++) out.push(gcmOpen(key, chunkNonce(i, i === n - 1), data.subarray(36 + i * SEG, Math.min(data.length, 36 + (i + 1) * SEG)), ''))
  return Buffer.concat(out)
}
/** §7.4: authenticate only the header + first chunk, given the first min(len, 36 + SEG) bytes. */
function checkKeyG(ik, ref, head, totalLength) {
  const info = blobInfo(ref)
  if (head.length !== Math.min(totalLength, 36 + SEG)) err('invalid_argument')
  if (totalLength <= 36 + SEG) {
    unrvb1(ik, ref, head)
    return
  }
  if (head.subarray(0, 4).toString('latin1') !== 'RVB1') err('malformed')
  const body = totalLength - 36
  const n = Math.ceil(body / SEG)
  const lastLen = body - (n - 1) * SEG
  if (lastLen <= 16) err('malformed')
  const key = hkdf(ik, head.subarray(4, 36), info, 32)
  gcmOpen(key, chunkNonce(0, false), head.subarray(36), '')
}
/** §5.7.1: encrypting a blob with a retired item key is refused. */
function encryptRefusal(ik, retiredFps, ref) {
  blobInfo(ref)
  if (retiredFps.includes(fpIk(ik))) err('retired_item_key')
}
function mutate(ct, m) {
  const d = Buffer.from(ct)
  if (m.op === 'flip_byte') {
    d[m.offset] ^= m.mask
    return d
  }
  if (m.op === 'truncate') return d.subarray(0, m.length)
  if (m.op === 'swap_chunks') {
    const a = Buffer.from(d.subarray(36 + m.a * SEG, 36 + (m.a + 1) * SEG))
    d.copy(d, 36 + m.a * SEG, 36 + m.b * SEG, 36 + (m.b + 1) * SEG)
    a.copy(d, 36 + m.b * SEG)
    return d
  }
  throw new Error(`unknown mutation ${m.op}`)
}

// ---- §8 setup QR -----------------------------------------------------------------------
const UNRESERVED = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~'
function pctEnc(s) {
  let out = ''
  for (const byte of Buffer.from(s, 'utf8')) {
    const ch = String.fromCharCode(byte)
    out += byte < 128 && UNRESERVED.includes(ch) ? ch : '%' + byte.toString(16).toUpperCase().padStart(2, '0')
  }
  return out
}
function pctDec(s) {
  const bytes = []
  for (let i = 0; i < s.length; i++) {
    if (s[i] === '%') {
      const h = s.slice(i + 1, i + 3)
      if (!/^[0-9a-fA-F]{2}$/.test(h)) err('malformed')
      bytes.push(parseInt(h, 16))
      i += 2
    } else bytes.push(...Buffer.from(s[i], 'utf8'))
  }
  return strictUtf8(Buffer.from(bytes))
}
function checkServer(url, code) {
  for (const ch of url) if (ch.charCodeAt(0) < 0x21 || ch.charCodeAt(0) > 0x7e) err(code)
  let rest
  let http = false
  if (url.startsWith('https://')) rest = url.slice(8)
  else if (url.startsWith('http://')) {
    rest = url.slice(7)
    http = true
  } else err(code)
  let end = rest.length
  for (const stop of ['/', '?', '#']) if (rest.indexOf(stop) >= 0) end = Math.min(end, rest.indexOf(stop))
  const authority = rest.slice(0, end)
  if (authority.includes('@')) err(code)
  let host
  let port = ''
  if (authority.startsWith('[')) {
    const close = authority.indexOf(']')
    if (close < 2) err(code)
    host = authority.slice(0, close + 1)
    for (const ch of host.slice(1, -1)) if (!'0123456789abcdefABCDEF:.'.includes(ch)) err(code)
    const after = authority.slice(close + 1)
    if (after !== '') {
      if (after[0] !== ':') err(code)
      port = after.slice(1)
      if (port === '') err(code)
    }
  } else {
    const colon = authority.indexOf(':')
    host = colon < 0 ? authority : authority.slice(0, colon)
    if (colon >= 0) {
      port = authority.slice(colon + 1)
      if (port === '') err(code)
    }
    if (host === '' || host.includes('[') || host.includes(']')) err(code)
  }
  if (port !== '' && !/^[0-9]{1,5}$/.test(port)) err(code)
  host = host.toLowerCase()
  if (http) {
    const oct = host.split('.')
    const v4 = oct.length === 4 && oct[0] === '127' && oct.every((o) => /^[0-9]{1,3}$/.test(o) && Number(o) <= 255)
    if (!(host === 'localhost' || host === '[::1]' || v4)) err('insecure_server')
  }
}
function formatQr(server, token, sk) {
  checkServer(server, 'invalid_argument')
  return `raven-setup:v1?server=${pctEnc(server)}&token=${pctEnc(token)}&sk=${sk}`
}
function parseQr(input) {
  const PREFIX = 'raven-setup:v1?'
  if (!input.startsWith(PREFIX)) {
    const m = /^raven-setup:v([0-9]+)\?/.exec(input)
    if (m) err('unsupported_version')
    err('malformed')
  }
  const fields = {}
  for (const part of input.slice(PREFIX.length).split('&')) {
    const eq = part.indexOf('=')
    if (eq < 0) err('malformed')
    const k = part.slice(0, eq)
    if (Object.hasOwn(fields, k)) err('malformed')
    fields[k] = pctDec(part.slice(eq + 1))
  }
  for (const k of ['server', 'token', 'sk']) if (!Object.hasOwn(fields, k)) err('malformed')
  checkServer(fields.server, 'malformed')
  const sk = parseSk(fields.sk)
  return { server: fields.server, token: fields.token, secret_key: formatSk(sk.acct, sk.bytes) }
}

// =========================================================================================
const NOTE = '6f1c2a9e-3b4d-4e5f-8a7b-9c0d1e2f3a4b'
const NOTE2 = '0b7e4c1d-2a3f-4b5c-9d8e-7f6a5b4c3d2e'
const FILE = 'c3d2e1f0-a9b8-4c7d-8e6f-5a4b3c2d1e0f'
const HNOTE = '9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d'
const PAGE = '1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d'
const ACCT = 'B4VEN2'
const ACCT2 = 'Q7MZ3K'
const SK_BYTES = fixed('secret key', 16)
const SK = formatSk(ACCT, SK_BYTES)
const SK_OTHER = formatSk(ACCT, fixed('other secret key', 16))
const SK_OTHER_ACCT = formatSk(ACCT2, SK_BYTES)
const SK_NEW = formatSk(ACCT, fixed('new secret key after a lost device', 16))
const PASSWORD = 'correct horse battery staple'
const NEW_PASSWORD = 'a new password after a lost device'
const meta = {
  generator: 'shared/crypto/vectors/generate.mjs (node:crypto, independent of the TypeScript implementation)',
  spec: 'shared/crypto/SPEC.md',
}
const clone = (o) => JSON.parse(JSON.stringify(o))

function primitives() {
  return {
    ...meta,
    description: 'Published known-answer tests for the primitives every port uses (sanity: the platform library is wired right).',
    hkdf_sha256: [
      {
        name: 'RFC 5869 A.1',
        ikm_hex: '0b'.repeat(22),
        salt_hex: '000102030405060708090a0b0c',
        info_hex: 'f0f1f2f3f4f5f6f7f8f9',
        length: 42,
        okm_hex: '3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865',
      },
    ],
    pbkdf2_sha256: [
      {
        name: 'RFC 7914 §11',
        password_utf8: 'passwd',
        salt_utf8: 'salt',
        iterations: 1,
        length: 64,
        dk_hex: '55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783',
      },
    ],
  }
}

function password() {
  const ok = (name, input) => ({ name, input, prepared_hex: hex(prep(input)) })
  const bad = (name, input, expected) => ({ name, input, error: computeError(expected, () => prep(input)) })
  return {
    ...meta,
    description: 'SPEC.md §2.1: trim Unicode White_Space at both ends, then NFKD, then UTF-8.',
    vectors: [
      ok('ascii unchanged', PASSWORD),
      ok('surrounding spaces, tab and newline trimmed', ' \t correct horse \n'),
      ok('inner spaces kept', 'a  b'),
      ok('precomposed ä decomposes', 'p\u00e4ssw\u00f6rd'),
      ok('already decomposed stays', 'pa\u0308ssword'),
      ok('full-width letters fold', '\uff50\uff41\uff53\uff53'),
      ok('ligature fi folds', '\ufb01sh'),
      ok('no-break and ideographic spaces trimmed', '\u00a0x\u3000'),
      ok('U+0085 NEXT LINE is White_Space: trimmed', '\u0085pw\u0085'),
      ok('U+FEFF is not White_Space: kept (unlike JavaScript trim)', '\ufeffpw\ufeff'),
      ok('U+00A8 trims nothing, then NFKD makes a leading space that stays (trim before NFKD)', '\u00a8pw'),
      ok('emoji kept', 'raven \u{1f426}\u200d\u2b1b'),
      bad('empty', '', 'bad_password'),
      bad('only whitespace', ' \u2003\n', 'bad_password'),
      bad('unassigned code point U+0378', 'pass\u0378word', 'bad_password'),
      bad('noncharacter U+FFFF', 'pass\uffffword', 'bad_password'),
      bad('noncharacter U+10FFFF', 'pass\u{10ffff}word', 'bad_password'),
      bad('unassigned plane-14 code point U+E0080', 'pass\u{e0080}', 'bad_password'),
    ],
  }
}

function secretKey() {
  const f = (name, acct, bytes) => ({ name, account_id: acct, bytes_hex: hex(bytes), formatted: formatSk(acct, bytes) })
  const ok = (name, input) => {
    const r = parseSk(input)
    return { name, input, account_id: r.acct, bytes_hex: hex(r.bytes) }
  }
  const bad = (name, input, expected) => ({ name, input, error: computeError(expected, () => parseSk(input)) })
  const compact = SK.replace(/-/g, '')
  const data = b32(SK_BYTES)
  const badPadData = data.slice(0, 25) + CK[(CK.indexOf(data[25]) & ~3) | 1]
  return {
    ...meta,
    description: 'SPEC.md §3: Crockford base32 Secret Key, R1-<account>-<26 data chars>-<5 checksum chars> in groups 6-5-5-5-5-5.',
    format: [f('main vector key', ACCT, SK_BYTES), f('all zero bits', ACCT2, Buffer.alloc(16)), f('all one bits', ACCT2, Buffer.alloc(16, 0xff))],
    parse: [
      ok('canonical', SK),
      ok('lower case', SK.toLowerCase()),
      ok('no hyphens', compact),
      ok('spaces instead of hyphens', SK.replace(/-/g, ' ')),
      ok('no-break spaces and a tab as separators', SK.replace(/-/g, '\u00a0').replace('\u00a0', '\t')),
      ok('O for 0, l for 1', 'R1' + SK.slice(2).replace(/0/g, 'O').replace(/1/g, 'l')),
      bad('bad checksum', SK.slice(0, 10) + (SK[10] === '0' ? '1' : '0') + SK.slice(11), 'bad_secret_key'),
      bad('one character short', compact.slice(0, -1), 'bad_secret_key'),
      bad('one character long', compact + '0', 'bad_secret_key'),
      bad('U is not in the alphabet', SK.slice(0, -1) + 'U', 'bad_secret_key'),
      bad('non-zero padding bits', group(ACCT, badPadData + checksum(ACCT, badPadData)), 'bad_secret_key'),
      bad('unknown version R2', 'R2' + SK.slice(2), 'unsupported_version'),
      bad('no version', SK.slice(3), 'bad_secret_key'),
      bad('empty', '', 'bad_secret_key'),
      bad('dotless ı is not i (ASCII-only case folding)', SK.replace(/1/g, '\u0131').replace(/^R\u0131/, 'R1'), 'bad_secret_key'),
      bad('U+FEFF is not a separator', SK.replace('-', '-\ufeff'), 'bad_secret_key'),
    ],
  }
}

function keyset() {
  const salt = fixed('kdf salt', 16)
  const derivation = (name, pw, acct, skBytes) => {
    const d = derive(pw, acct, skBytes, salt, ITER)
    return {
      name,
      password: pw,
      secret_key: formatSk(acct, skBytes),
      salt_hex: hex(salt),
      iterations: ITER,
      prepared_password_hex: hex(d.prepared),
      p_salt_hex: hex(d.pSalt),
      p_hex: hex(d.p),
      s_hex: hex(d.s),
      auk_hex: hex(d.auk),
    }
  }
  const build = ({ pw = PASSWORD, skBytes = SK_BYTES, kdfSalt = salt, keys, active, state = 'migrating' }) => {
    const { auk } = derive(pw, ACCT, skBytes, kdfSalt, ITER)
    return {
      format: 1,
      accountId: ACCT,
      unlock: { '2skd': { kdf: { alg: 'pbkdf2-sha256', iterations: ITER, salt: b64(kdfSalt) } } },
      vaultKeys: keys.map(({ kid, vk, nonce, createdAt, retired }) => ({
        kid,
        createdAt,
        ...(retired ? { retired: true } : {}),
        wrapped: { '2skd': b64(box(auk, nonce, vk, wrapAad(ACCT, kid))) },
      })),
      activeKid: active,
      state,
      minClient: 1,
      revision: 0,
    }
  }
  const k1 = { kid: 1, vk: fixed('vault key 1', 32), nonce: fixed('keyset nonce 1', 12), createdAt: '2026-11-15T00:00:00.000Z' }
  const k2 = { kid: 2, vk: fixed('vault key 2', 32), nonce: fixed('keyset nonce 2', 12), createdAt: '2026-12-01T00:00:00.000Z' }
  const k3s = { kid: 3, vk: fixed('vault key 3 sticky rotation', 32), nonce: fixed('keyset nonce 3 sticky rotation', 12), createdAt: '2027-01-01T00:00:00.000Z' }
  const stickyProgress = { highest_active_kid: 2, saw_encrypted: true, retired_kids: [1] }
  const base = build({ keys: [k1], active: 1 })
  const rotated = build({ keys: [k1, k2], active: 2, state: 'encrypted' })
  // §5.8: a writer carries the device's sticky retired kids into the keyset it writes
  const stickyRotated = build({ keys: [{ ...k1, retired: true }, k2, k3s], active: 3, state: 'encrypted' })
  const forward = clone(base)
  forward.unlock.recovery = { kdf: { alg: 'future-kdf', salt: b64(fixed('recovery salt', 16)) } }
  forward.vaultKeys[0].wrapped.recovery = b64(fixed('recovery wrap 1', 60))
  forward.futureField = { note: 'unknown top-level fields are ignored' }
  // §5.7 lost a device: new Secret Key + password, fresh salt, kid 1 re-wrapped and retired, kid 2 new and active
  const rekeySalt = fixed('kdf salt after a lost device', 16)
  const rk1 = { ...k1, nonce: fixed('rekey rewrap nonce 1', 12), retired: true }
  const rk2 = { kid: 2, vk: fixed('vault key after a lost device', 32), nonce: fixed('rekey new key nonce', 12), createdAt: '2026-12-24T00:00:00.000Z' }
  const newSkBytes = parseSk(SK_NEW).bytes
  const rekeyed = build({ pw: NEW_PASSWORD, skBytes: newSkBytes, kdfSalt: rekeySalt, keys: [rk1, rk2], active: 2, state: 'encrypted' })
  const dropped = clone(rekeyed)
  dropped.vaultKeys = dropped.vaultKeys.filter((e) => e.retired !== true)
  const encryptedBase = { ...clone(base), state: 'encrypted' }

  const positive = (name, ks, pw, sk, extra = {}) => {
    const keys = unlock(ks, pw, sk, extra.progress)
    return { name, password: pw, secret_key: sk, ...extra, keyset: ks, vault_keys: Object.fromEntries(Object.entries(keys).map(([k, v]) => [k, hex(v)])), active_kid: ks.activeKid, retired_kids: effectiveRetired(ks, extra.progress) }
  }
  const patched = (fn, from = base) => {
    const c = clone(from)
    fn(c)
    return c
  }
  const neg = (name, ks, expected, { pw = PASSWORD, sk = SK, progress } = {}) => ({
    name,
    keyset: ks,
    password: pw,
    secret_key: sk,
    ...(progress ? { progress } : {}),
    error: computeError(expected, () => unlock(ks, pw, sk, progress)),
  })
  const flipWrap = (c) => {
    const w = Buffer.from(c.vaultKeys[0].wrapped['2skd'], 'base64')
    w[w.length - 1] ^= 1
    c.vaultKeys[0].wrapped['2skd'] = b64(w)
  }
  const saltB64 = base.unlock['2skd'].kdf.salt
  const nonCanonSalt = saltB64.slice(0, 21) + 'B' + saltB64.slice(22) // '==' tail: the 22nd char's low 4 bits must be zero
  const writeCheck = (op, ks) => {
    assertWritable(ks)
    // §5.5: kids only grow; a rotation or re-key needs max(kid) + 1 <= 65535
    if ((op === 'rotate' || op === 'rekey') && Math.max(...ks.vaultKeys.map((e) => e.kid)) >= 65535) err('kid_exhausted')
  }
  const refuse = (name, op, ks, expected) => ({ name, op, keyset: ks, password: PASSWORD, secret_key: SK, error: computeError(expected, () => writeCheck(op, ks)) })
  const kMax = { kid: 65535, vk: fixed('vault key 65535', 32), nonce: fixed('keyset nonce 65535', 12), createdAt: '2099-01-01T00:00:00.000Z' }
  const exhausted = build({ keys: [k1, kMax], active: 65535, state: 'encrypted' })
  // §5.8 NEW-L1: progress advances only when the device holds the active kid's vault key
  const forged = patched((c) => {
    c.vaultKeys.push({ kid: 65535, createdAt: '2026-12-31T00:00:00.000Z', wrapped: { '2skd': b64(fixed('junk wrap', 60)) } })
    c.activeKid = 65535
  }, rotated)
  const advance = (name, seen, ks, vaultKids, accountId = ACCT, keychainKids = []) => {
    const heldKids = sortedSet([...vaultKids, ...keychainKids]) // §5.8: held = vault ∪ Keychain
    validateKeyset(ks)
    const verified = accountId === ks.accountId && vaultKids.includes(ks.activeKid)
    if (verified) checkProgress(ks, seen) // only a keyset that passes §5.8 is accepted
    const listed = ks.vaultKeys.map((e) => e.kid)
    const result = verified
      ? {
          highest_active_kid: Math.max(seen.highest_active_kid, ks.activeKid),
          saw_encrypted: seen.saw_encrypted || ks.state === 'encrypted',
          retired_kids: sortedSet([...seen.retired_kids, ...effectiveRetired(ks), ...heldKids.filter((k) => !listed.includes(k))]),
        }
      : seen
    const retiredNow = effectiveRetired(ks, result)
    // only a verified keyset may make a device delete keys (a forged one could otherwise wipe the Keychain)
    const forget = verified ? sortedSet(heldKids.filter((k) => retiredNow.includes(k) || !listed.includes(k))) : []
    return { name, seen, keyset: ks, vault_account_id: accountId, vault_held_kids: vaultKids, keychain_kids: keychainKids, result, forget_kids: forget }
  }
  const unflagged = clone(rekeyed)
  delete unflagged.vaultKeys[0].retired

  return {
    ...meta,
    description:
      'SPEC.md §4 (2SKD) and §5 (keyset). `create`, `rotate` and `rekey` list the fixed randomness the writer must be given to reproduce `keyset` exactly. `progress` is the device state of §5.8.',
    derivation: [
      derivation('main', PASSWORD, ACCT, SK_BYTES),
      derivation('password needs preparation', ' p\u00e4ssw\u00f6rd\u3000', ACCT, SK_BYTES),
      derivation('other account id, same Secret Key bits', PASSWORD, ACCT2, SK_BYTES),
    ],
    keysets: [
      {
        ...positive('one vault key (setup)', base, PASSWORD, SK),
        create: { salt_hex: hex(salt), vault_key_hex: hex(k1.vk), nonce_hex: hex(k1.nonce), created_at: k1.createdAt, state: 'migrating' },
      },
      {
        ...positive('routine rotation: kid 2 active, kid 1 kept (does NOT revoke)', rotated, PASSWORD, SK),
        rotate_from: 'one vault key (setup)',
        rotate: { vault_key_hex: hex(k2.vk), nonce_hex: hex(k2.nonce), created_at: k2.createdAt, state: 'encrypted' },
      },
      {
        ...positive('rotation keeps a sticky retired kid: kid 1 comes out flagged retired', stickyRotated, PASSWORD, SK, { progress: stickyProgress }),
        rotate_from: 'routine rotation: kid 2 active, kid 1 kept (does NOT revoke)',
        rotate: { vault_key_hex: hex(k3s.vk), nonce_hex: hex(k3s.nonce), created_at: k3s.createdAt, state: 'encrypted' },
      },
      positive('unknown unlock method and fields are ignored on read (room for a recovery code, D10)', forward, PASSWORD, SK),
      {
        ...positive('lost a device: new secrets, kid 1 retired, kid 2 active', rekeyed, NEW_PASSWORD, SK_NEW),
        rekey_from: 'one vault key (setup)',
        rekey: {
          old_password: PASSWORD,
          old_secret_key: SK,
          salt_hex: hex(rekeySalt),
          rewrap_nonces_hex: [hex(rk1.nonce)],
          vault_key_hex: hex(rk2.vk),
          nonce_hex: hex(rk2.nonce),
          created_at: rk2.createdAt,
          state: 'encrypted',
        },
      },
      { ...positive('lost a device, done: retired kids dropped', dropped, NEW_PASSWORD, SK_NEW), drop_retired_from: 'lost a device: new secrets, kid 1 retired, kid 2 active' },
      positive('progress at the same kid and state is accepted', rotated, PASSWORD, SK, { progress: { highest_active_kid: 2, saw_encrypted: true, retired_kids: [] } }),
      positive('a kid this device saw retired stays retired when the keyset drops the flag', rotated, PASSWORD, SK, { progress: { highest_active_kid: 2, saw_encrypted: true, retired_kids: [1] } }),
    ],
    negative: [
      neg('wrong password', base, 'unlock_failed', { pw: 'correct horse battery stapler' }),
      neg('wrong Secret Key (same account)', base, 'unlock_failed', { sk: SK_OTHER }),
      neg('Secret Key of another account', base, 'wrong_account', { sk: SK_OTHER_ACCT }),
      neg('empty password', base, 'bad_password', { pw: '  ' }),
      neg('old secrets after a lost-device re-key', rekeyed, 'unlock_failed'),
      neg('tampered wrapped vault key', patched(flipWrap), 'unlock_failed'),
      neg('wrap moved to another kid', patched((c) => ((c.vaultKeys[0].kid = 2), (c.activeKid = 2))), 'unlock_failed'),
      neg('unknown keyset format 2', patched((c) => (c.format = 2)), 'unsupported_version'),
      neg('format as a string', patched((c) => (c.format = '1')), 'bad_keyset'),
      neg('lower-case account id', patched((c) => (c.accountId = c.accountId.toLowerCase())), 'bad_keyset'),
      neg('unknown kdf argon2id', patched((c) => (c.unlock['2skd'].kdf.alg = 'argon2id')), 'unsupported_kdf'),
      neg('iterations below 650000', patched((c) => (c.unlock['2skd'].kdf.iterations = 649999)), 'bad_keyset'),
      neg('iterations above 10000000', patched((c) => (c.unlock['2skd'].kdf.iterations = 10000001)), 'bad_keyset'),
      neg('iterations not an integer', patched((c) => (c.unlock['2skd'].kdf.iterations = 650000.5)), 'bad_keyset'),
      neg('salt not 16 bytes', patched((c) => (c.unlock['2skd'].kdf.salt = b64(Buffer.alloc(8)))), 'bad_keyset'),
      neg('salt non-canonical base64', patched((c) => (c.unlock['2skd'].kdf.salt = nonCanonSalt)), 'bad_keyset'),
      neg('no 2skd unlock method', patched((c) => delete c.unlock['2skd']), 'bad_keyset'),
      neg('no vault keys', patched((c) => (c.vaultKeys = [])), 'bad_keyset'),
      neg('kid 0', patched((c) => ((c.vaultKeys[0].kid = 0), (c.activeKid = 0))), 'bad_keyset'),
      neg('kid 65536', patched((c) => ((c.vaultKeys[0].kid = 65536), (c.activeKid = 65536))), 'bad_keyset'),
      neg('duplicate kid', patched((c) => c.vaultKeys.push(clone(c.vaultKeys[0]))), 'bad_keyset'),
      neg('wrapped key 59 bytes', patched((c) => (c.vaultKeys[0].wrapped['2skd'] = b64(Buffer.from(c.vaultKeys[0].wrapped['2skd'], 'base64').subarray(0, 59)))), 'bad_keyset'),
      neg('createdAt missing', patched((c) => delete c.vaultKeys[0].createdAt), 'bad_keyset'),
      neg('retired not a boolean', patched((c) => (c.vaultKeys[0].retired = 'yes')), 'bad_keyset'),
      neg('activeKid retired', patched((c) => (c.vaultKeys[1].retired = true), rotated), 'bad_keyset'),
      neg('activeKid not present', patched((c) => (c.activeKid = 9)), 'bad_keyset'),
      neg('unknown state', patched((c) => (c.state = 'done')), 'bad_keyset'),
      neg('minClient 0', patched((c) => (c.minClient = 0)), 'bad_keyset'),
      neg('revision -1', patched((c) => (c.revision = -1)), 'bad_keyset'),
      neg('rollback: activeKid lower than seen (rotation undone)', base, 'keyset_rollback', { progress: { highest_active_kid: 2, saw_encrypted: false, retired_kids: [] } }),
      neg('rollback: lost-device re-key undone', encryptedBase, 'keyset_rollback', { progress: { highest_active_kid: 2, saw_encrypted: true, retired_kids: [] } }),
      neg('rollback: state back to migrating after encrypted', base, 'keyset_rollback', { progress: { highest_active_kid: 1, saw_encrypted: true, retired_kids: [] } }),
      neg('rollback: activeKid is a kid this device saw retired', base, 'keyset_rollback', { progress: { highest_active_kid: 1, saw_encrypted: false, retired_kids: [1] } }),
    ],
    keyset_text: (() => {
      const text = JSON.stringify(base)
      const dup = (name, t) => ({ name, text: t, password: PASSWORD, secret_key: SK, error: computeError('bad_keyset', () => unlock(t, PASSWORD, SK)) })
      const pretty = JSON.stringify(base, null, 2)
      const keys = unlock(pretty, PASSWORD, SK)
      return {
        ok: [
          { name: 'pretty-printed keyset text', text: pretty, password: PASSWORD, secret_key: SK, vault_keys: Object.fromEntries(Object.entries(keys).map(([k, v]) => [k, hex(v)])) },
          ...[
            ['an unknown top-level member may hold a fraction or exponent number', text.slice(0, -1) + ',"futureRatio":1.5,"futureBig":6.5e5}'],
            ['a surrogate-pair escape is one code point (in createdAt)', text.replace('"createdAt":"2026-11-15T00:00:00.000Z"', '"createdAt":"2026-11-15T00:00:00.000Z \\ud83d\\udc26"')],
          ].map(([name, t]) => ({ name, text: t, password: PASSWORD, secret_key: SK, vault_keys: Object.fromEntries(Object.entries(unlock(t, PASSWORD, SK)).map(([k, v]) => [k, hex(v)])) })),
        ],
        errors: [
          dup('duplicate top-level member "state"', text.slice(0, -1) + ',"state":"plaintext"}'),
          dup('duplicate member written with an escape ("\\u0073tate")', text.slice(0, -1) + ',"\\u0073tate":"encrypted"}'),
          dup('duplicate "iterations" inside kdf', text.replace('"iterations":650000', '"iterations":650000,"iterations":650000')),
          dup('duplicate "kid" inside a vaultKeys entry', text.replace('"kid":1,', '"kid":1,"kid":1,')),
          dup('duplicate "activeKid"', text.slice(0, -1) + ',"activeKid":1}'),
          dup('trailing comma', text.slice(0, -1) + ',}'),
          dup('trailing characters', text + 'x'),
          dup('iterations written 650000.0 (a fraction is never an integer)', text.replace('"iterations":650000', '"iterations":650000.0')),
          dup('iterations written 6.5e5 (an exponent is never an integer)', text.replace('"iterations":650000', '"iterations":6.5e5')),
          dup('activeKid written 1.0', text.replace('"activeKid":1', '"activeKid":1.0')),
          dup('revision written 0e0', text.replace('"revision":0', '"revision":0e0')),
          dup('format written 1.0', text.replace('"format":1', '"format":1.0')),
          dup('lone high surrogate escape in createdAt', text.replace('"createdAt":"2026-11-15T00:00:00.000Z"', '"createdAt":"\\ud800"')),
          dup('lone low surrogate escape in an unknown member', text.slice(0, -1) + ',"future":"x\\udc00y"}'),
          dup('reversed surrogate pair escape', text.slice(0, -1) + ',"future":"\\udc26\\ud83d"}'),
        ],
      }
    })(),
    write_refusals: [
      refuse('rotate refuses an unknown unlock method', 'rotate', forward, 'unknown_unlock_method'),
      refuse('change secrets refuses an unknown unlock method', 'change_secrets', forward, 'unknown_unlock_method'),
      refuse('lost-device re-key refuses an unknown unlock method', 'rekey', forward, 'unknown_unlock_method'),
      refuse('dropping retired keys refuses an unknown wrap', 'drop_retired', patched((c) => (c.vaultKeys[0].wrapped.recovery = b64(fixed('x', 60)))), 'unknown_unlock_method'),
      refuse('rotation with kid 65535 present: no kid left', 'rotate', exhausted, 'kid_exhausted'),
      refuse('lost-device re-key with kid 65535 present: no kid left', 'rekey', exhausted, 'kid_exhausted'),
    ],
    progress_advance: [
      advance('verified keyset advances', { highest_active_kid: 1, saw_encrypted: false, retired_kids: [] }, rotated, [1, 2]),
      advance('forged activeKid 65535 with a junk wrap changes nothing', { highest_active_kid: 2, saw_encrypted: true, retired_kids: [] }, forged, [1, 2]),
      advance('a keyset for another account changes nothing', { highest_active_kid: 1, saw_encrypted: false, retired_kids: [] }, rotated, [1, 2], ACCT2),
      advance('after the forgery the genuine keyset is still accepted and advances nothing new', { highest_active_kid: 2, saw_encrypted: true, retired_kids: [] }, rotated, [1, 2]),
      advance('a lost-device re-key records kid 1 as retired; its key must be forgotten', { highest_active_kid: 1, saw_encrypted: true, retired_kids: [] }, rekeyed, [1, 2]),
      advance('after the drop kid 1 is no longer listed: still retired, still forgotten', { highest_active_kid: 2, saw_encrypted: true, retired_kids: [] }, dropped, [1, 2]),
      advance('re-enrolment by password: the vault holds only kid 2, the Keychain still has kid 1 → retired and forgotten', { highest_active_kid: 1, saw_encrypted: true, retired_kids: [] }, dropped, [2], ACCT, [1]),
      advance('a key only in the Keychain does not verify a keyset', { highest_active_kid: 1, saw_encrypted: true, retired_kids: [] }, dropped, [1], ACCT, [2]),
      advance('a keyset that clears retired:true cannot un-retire kid 1 (sticky)', { highest_active_kid: 2, saw_encrypted: true, retired_kids: [1] }, unflagged, [1, 2]),
    ],
  }
}

function envelopes() {
  const vk1 = fixed('vault key 1', 32)
  const vk2 = fixed('vault key 2', 32)
  const vault = { keys: { 1: vk1, 2: vk2 } }
  const sealV = (name, type, id, field, kid, label, plaintext) => {
    const ik = fixed(`ik ${label}`, 32)
    const ikNonce = fixed(`ik nonce ${name}`, 12)
    const nonce = fixed(`nonce ${name}`, 12)
    const envelope = seal(vault, type, id, field, kid, ik, ikNonce, nonce, plaintext)
    if (openEnv(vault, type, id, field, envelope).text !== plaintext) throw new Error('generator: own round trip failed')
    return { name, type, id, field, kid, ik_hex: hex(ik), ik_nonce_hex: hex(ikNonce), nonce_hex: hex(nonce), plaintext, envelope }
  }
  const fileMeta = JSON.stringify({ name: 'Grüße – plan.pdf', mime: 'application/pdf', ext: 'pdf' })
  const seals = [
    sealV('note title', 'note', NOTE, 'title', 1, 'note', 'meeting notes'),
    sealV('note content', 'note', NOTE, 'content', 1, 'note', '---\ntags: [raven]\n---\n# heading\n\nsee [[other note]] and ![[file.pdf]] \u{1f426}\u200d\u2b1b\n'),
    sealV('empty content', 'note', NOTE2, 'content', 1, 'note2', ''),
    sealV('note title under kid 2', 'note', NOTE2, 'title', 2, 'note2', 'rotated'),
    sealV('file meta', 'file', FILE, 'meta', 1, 'file', fileMeta),
    sealV('hnote title', 'hnote', HNOTE, 'title', 2, 'hnote', 'sketches'),
    sealV('upper-case id (Swift UUID) seals as its lower-case form', 'hnote', HNOTE.toUpperCase(), 'title', 2, 'hnote', 'upper'),
  ]
  const [title, content] = seals
  const raw = decodeEnv(title.envelope)
  const mut = (fn) => {
    const b = Buffer.from(raw)
    fn(b)
    return encodeEnv(b)
  }
  const badUtf8 = sealBytes(vault, 'note', NOTE, 'title', 1, fixed('ik note', 32), fixed('ik nonce bad utf8', 12), fixed('nonce bad utf8', 12), Buffer.from([0x6f, 0x6b, 0xff, 0xfe]))
  const lastChar = (env) => {
    const A = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_'
    return env.slice(0, -1) + A[A.indexOf(env[env.length - 1]) + 1]
  }
  const openErr = (name, envelope, expected, over = {}) => {
    const v = { name, type: 'note', id: NOTE, field: 'title', envelope, ...over }
    return { ...v, error: computeError(expected, () => openEnv(vault, v.type, v.id, v.field, v.envelope)) }
  }
  // §5.7: a vault after a lost-device re-key: kid 1 retired, kid 3 active
  const vk3 = fixed('vault key 3 after a lost device', 32)
  const freshRvault = () => ({ keys: { 1: vk1, 3: vk3 }, retired: [1] })
  const rvault = freshRvault()
  const newIk = fixed('ik note after a lost device', 32)
  const nonceSet = (tag) => Object.fromEntries(['title', 'content'].map((f) => [f, { ik_nonce_hex: hex(fixed(`${tag} ik nonce ${f}`, 12)), nonce_hex: hex(fixed(`${tag} nonce ${f}`, 12)) }]))
  const rekeyNonces = nonceSet('rekey')
  const { out: rekeyOut } = rekeyItemG(freshRvault(), 3, 'note', NOTE, { title: title.envelope, content: content.envelope }, newIk, rekeyNonces)
  // replay: after the re-key the server hands back the OLD title envelope
  const replayVault = freshRvault()
  const replayed = openEnv(replayVault, 'note', NOTE, 'title', title.envelope)
  const replay = {
    name: 'server replays the old title after the re-key',
    type: 'note',
    id: NOTE,
    field: 'title',
    envelope: title.envelope,
    plaintext: replayed.text,
    must_rekey: replayed.mustRekey,
    reseal_with_opened_key_error: computeError('retired_item_key', () => seal(replayVault, 'note', NOTE, 'title', 3, replayed.ik, fixed('r1', 12), fixed('r2', 12), 'edited')),
    after_drop_vault_kids: [3],
    after_drop_error: computeError('unknown_kid', () => openEnv({ keys: { 3: vk3 } }, 'note', NOTE, 'title', title.envelope)),
  }
  if (!replay.must_rekey) throw new Error('generator: replay must_rekey')
  // an item whose fields carry different item keys can't be re-keyed
  const otherContent = seal({ keys: { 1: vk1 } }, 'note', NOTE, 'content', 1, fixed('ik note other', 32), fixed('mismatch n1', 12), fixed('mismatch n2', 12), 'content under another item key')
  const mismatch = {
    name: 'title and content carry different item keys',
    type: 'note',
    id: NOTE,
    input: { title: title.envelope, content: otherContent },
    new_ik_hex: hex(newIk),
    error: computeError('item_key_mismatch', () => rekeyItemG(freshRvault(), 3, 'note', NOTE, { title: title.envelope, content: otherContent }, newIk, rekeyNonces)),
  }
  // conflict / resume: the server row is an old envelope again; the job re-applies ITS new item key
  const conflictNonces = nonceSet('conflict')
  const cv = freshRvault()
  const serverOld = openEnv(cv, 'note', NOTE, 'title', title.envelope)
  const conflict = {
    name: 'conflict after push: server shows the old title, re-sealed with the job\'s new item key',
    type: 'note',
    id: NOTE,
    job_new_ik_hex: hex(newIk),
    server: { title: title.envelope },
    nonces: { title: conflictNonces.title },
    output: { title: seal(cv, 'note', NOTE, 'title', 3, newIk, unhex(conflictNonces.title.ik_nonce_hex), unhex(conflictNonces.title.nonce_hex), serverOld.text) },
  }
  const sealErr = (name, v, expected) => ({
    name,
    ...v,
    error: computeError(expected, () => seal(rvault, v.type, v.id, v.field, v.kid, fixed('ik x', 32), fixed('n1', 12), fixed('n2', 12), v.plaintext)),
  })
  const classifyV = (value, strict, expected) => {
    if (expected === 'plaintext_rejected') return { value, strict, error: computeError(expected, () => classify(value, strict)) }
    const result = classify(value, strict)
    if (result !== expected) throw new Error('generator: classify')
    return { value, strict, result }
  }
  return {
    ...meta,
    description:
      'SPEC.md §6. `vault` holds raw vault keys by kid (active kid 2). seal: sealField with the fixed item key and nonces must produce `envelope` (ids canonicalised, §6.5); openField must return `plaintext`. `rekey` is the §5.7 item step under `rekey_vault`.',
    vault: { account_id: ACCT, active_kid: 2, vault_keys: { 1: hex(vk1), 2: hex(vk2) } },
    seal: seals,
    open_errors: [
      openErr('flipped tag (last byte)', mut((b) => (b[b.length - 1] ^= 1)), 'decrypt_failed'),
      openErr('flipped ciphertext byte', mut((b) => (b[80] ^= 0x40)), 'decrypt_failed'),
      openErr('flipped wrapped item key', mut((b) => (b[20] ^= 1)), 'decrypt_failed'),
      openErr('wrong item id', title.envelope, 'decrypt_failed', { id: NOTE2 }),
      openErr('wrong type (note title opened as hnote title)', title.envelope, 'decrypt_failed', { type: 'hnote' }),
      openErr('swapped fields (title opened as content)', title.envelope, 'decrypt_failed', { field: 'content' }),
      openErr('swapped fields (content opened as title)', content.envelope, 'decrypt_failed'),
      openErr('kid changed to another known kid', mut((b) => (b[2] = 2)), 'decrypt_failed'),
      openErr('kid not in the vault', mut((b) => (b[2] = 7)), 'unknown_kid'),
      openErr('kid 0', mut((b) => (b[2] = 0)), 'malformed'),
      openErr('unknown version byte 2', mut((b) => (b[0] = 2)), 'unsupported_version'),
      openErr('empty rv1:', 'rv1:', 'malformed'),
      openErr('short rv1: that only looks like an envelope', 'rv1:AQAB', 'malformed'),
      openErr('truncated to 90 bytes', encodeEnv(raw.subarray(0, 90)), 'malformed'),
      openErr('not base64url', title.envelope.slice(0, 50) + '+' + title.envelope.slice(51), 'malformed'),
      openErr('base64url with padding', title.envelope + '=', 'malformed'),
      openErr('wrong prefix', 'rv2:' + title.envelope.slice(4), 'malformed'),
      openErr('non-canonical base64url tail', lastChar(title.envelope), 'malformed'),
      openErr('plaintext is not valid UTF-8', badUtf8, 'malformed'),
      openErr('invalid_argument: note has no meta field', title.envelope, 'invalid_argument', { field: 'meta' }),
      openErr('invalid_argument: file has no title field', title.envelope, 'invalid_argument', { type: 'file' }),
      openErr('invalid_argument: unknown type', title.envelope, 'invalid_argument', { type: 'folder' }),
      openErr('invalid_argument: id with the | separator', title.envelope, 'invalid_argument', { id: 'a|b' }),
      openErr('invalid_argument: empty id', title.envelope, 'invalid_argument', { id: '' }),
      openErr('invalid_argument: id of 129 characters', title.envelope, 'invalid_argument', { id: 'a'.repeat(129) }),
      openErr('invalid_argument: non-ASCII id', title.envelope, 'invalid_argument', { id: 'é' }),
    ],
    detect: [
      { input: title.envelope, is_envelope: true },
      { input: seals[2].envelope, is_envelope: true },
      { input: 'meeting notes', is_envelope: false },
      { input: '', is_envelope: false },
      { input: 'rv1:', is_envelope: true },
      { input: 'rv1:not an envelope at all', is_envelope: true },
      { input: ' ' + title.envelope, is_envelope: false },
      { input: 'RV1:' + title.envelope.slice(4), is_envelope: false },
      { input: 'rv2:' + title.envelope.slice(4), is_envelope: false },
    ].map((d) => {
      if ((classify(d.input, false) === 'envelope') !== d.is_envelope) throw new Error('generator: detect')
      return d
    }),
    classify: [
      classifyV(title.envelope, false, 'envelope'),
      classifyV(title.envelope, true, 'envelope'),
      classifyV('rv1:garbage', true, 'envelope'),
      classifyV('legacy plaintext title', false, 'plaintext'),
      classifyV('', false, 'plaintext'),
      classifyV('legacy plaintext title', true, 'plaintext_rejected'),
      classifyV('', true, 'plaintext_rejected'),
    ],
    rekey_vault: { account_id: ACCT, active_kid: 3, vault_keys: { 1: hex(vk1), 3: hex(vk3) }, retired_kids: [1] },
    rekey: {
      name: 'lost a device: note title + content move from kid 1 / old item key to kid 3 / new item key',
      type: 'note',
      id: NOTE,
      input: { title: title.envelope, content: content.envelope },
      old_ik_hex: title.ik_hex,
      new_ik_hex: hex(newIk),
      old_ik_fingerprint: fpIk(unhex(title.ik_hex)),
      new_ik_fingerprint: fpIk(newIk),
      nonces: rekeyNonces,
      output: rekeyOut,
    },
    rekey_replay: replay,
    sticky_retired: (() => {
      // §5.8: the keyset no longer flags kid 1, but this device saw it retired
      const v = { keys: { 1: vk1, 3: vk3 }, retired: [1] }
      const o = openEnv(v, 'note', NOTE, 'title', title.envelope)
      return {
        name: 'kid 1 is still retired for a device that saw it retired, whatever the keyset says',
        keyset_retired_kids: [],
        progress_retired_kids: [1],
        vault_keys: { 1: hex(vk1), 3: hex(vk3) },
        active_kid: 3,
        type: 'note',
        id: NOTE,
        field: 'title',
        envelope: title.envelope,
        must_rekey: o.mustRekey,
      }
    })(),
    file_meta: (() => {
      const decodeMeta = (t) => {
        const o = strictJson(t, 'malformed')
        if (o === null || typeof o !== 'object' || Array.isArray(o) || typeof o.name !== 'string' || typeof o.mime !== 'string' || typeof o.ext !== 'string') err('malformed')
        return { name: o.name, mime: o.mime, ext: o.ext }
      }
      const ok = (name, plaintext) => ({ name, plaintext, meta: decodeMeta(plaintext) })
      const bad = (name, plaintext) => ({ name, plaintext, error: computeError('malformed', () => decodeMeta(plaintext)) })
      return {
        ok: [
          ok('canonical', fileMeta),
          ok('surrogate-pair escape in the name; an extra member with an exponent number', '{"name":"\\ud83d\\udc26.pdf","mime":"image/png","ext":"png","extra":2.5e3}'),
          ok('other member order, an extra member, escapes and a leading U+FEFF in the name', '{"ext":"pdf","extra":1,"mime":"application\\/pdf","name":"\ufeffr\\u00e9sum\u00e9.pdf"}'),
        ],
        errors: [
          bad('duplicate "name"', '{"name":"a.pdf","mime":"application/pdf","ext":"pdf","name":"b.pdf"}'),
          bad('duplicate "mime" written with an escape', '{"name":"a.pdf","mime":"application/pdf","ext":"pdf","\\u006dime":"text/html"}'),
          bad('not an object', '["a.pdf"]'),
          bad('name is not a string', '{"name":1,"mime":"application/pdf","ext":"pdf"}'),
          bad('not JSON', 'a.pdf'),
          bad('lone surrogate escape in the name', '{"name":"\\ud800.pdf","mime":"application/pdf","ext":"pdf"}'),
        ],
      }
    })(),
    rekey_errors: [mismatch],
    rekey_conflict: conflict,
    seal_errors: [
      sealErr('sealing under a retired kid', { type: 'note', id: NOTE, field: 'title', kid: 1, plaintext: 'x' }, 'retired_kid'),
      sealErr('sealing under an unknown kid', { type: 'note', id: NOTE, field: 'title', kid: 2, plaintext: 'x' }, 'unknown_kid'),
      sealErr('sealing a field the type does not have', { type: 'hnote', id: HNOTE, field: 'content', kid: 3, plaintext: 'x' }, 'invalid_argument'),
    ],
  }
}

function blobs() {
  const ik = fixed('ik file', 32)
  const fileRef = { type: 'file', itemId: FILE, blobId: FILE, kind: 'original' }
  const pageRef = { type: 'hnote', itemId: HNOTE, blobId: PAGE, kind: 'drawing' }
  const cts = {}
  const v = (name, ref, plain, plainSpec) => {
    const salt = fixed(`blob salt ${name}`, 32)
    const ct = rvb1(ik, ref, salt, plain)
    if (!unrvb1(ik, ref, ct).equals(plain)) throw new Error('generator: own blob round trip failed')
    cts[name] = { ct, ref }
    const out = { name, ref, salt_hex: hex(salt), plaintext: plainSpec, plaintext_len: plain.length, ciphertext_len: ct.length, ciphertext_sha256: hex(sha(ct)) }
    if (ct.length <= 116) out.ciphertext_hex = hex(ct)
    return out
  }
  const text = Buffer.from('PencilKit drawing bytes', 'utf8')
  const vectors = [
    v('empty', fileRef, Buffer.alloc(0), { hex: '' }),
    v('1 byte', fileRef, Buffer.from([0x2a]), { hex: '2a' }),
    v('short text, hnote page drawing', pageRef, text, { hex: hex(text) }),
    v('upper-case ids derive the same key', { ...pageRef, itemId: HNOTE.toUpperCase(), blobId: PAGE.toUpperCase() }, text, { hex: hex(text) }),
    v('exactly 1 MiB', fileRef, pattern(MiB), { pattern_len: MiB }),
    v('1 MiB + 1', fileRef, pattern(MiB + 1), { pattern_len: MiB + 1 }),
    v('5 MiB', fileRef, pattern(5 * MiB), { pattern_len: 5 * MiB }),
  ]
  const neg = (name, spec, expected) => {
    let data
    let ref
    if (spec.ciphertext_hex !== undefined) {
      data = unhex(spec.ciphertext_hex)
      ref = spec.ref
    } else {
      data = spec.mutation ? mutate(cts[spec.base].ct, spec.mutation) : cts[spec.base].ct
      ref = spec.ref ?? cts[spec.base].ref
    }
    return { name, ...spec, error: computeError(expected, () => unrvb1(ik, ref, data)) }
  }
  const keyCheck = (name, base, key, expected, mutation) => {
    const ct = mutation ? mutate(cts[base].ct, mutation) : cts[base].ct
    const head = ct.subarray(0, Math.min(ct.length, 36 + SEG))
    const v = { name, base, ref: cts[base].ref, ik_hex: hex(key), ...(mutation ? { mutation } : {}), head_length: head.length, length: ct.length }
    if (expected === 'ok') {
      checkKeyG(key, cts[base].ref, head, ct.length)
      return { ...v, ok: true }
    }
    return { ...v, error: computeError(expected, () => checkKeyG(key, cts[base].ref, head, ct.length)) }
  }
  const noLastFlag = rvb1(ik, fileRef, fixed('blob salt missing last flag', 32), Buffer.from('hello', 'utf8'), { forceLastFlag: false })
  const newIk = fixed('ik file after a lost device', 32)
  const rekeySalt = fixed('blob salt after a lost device', 32)
  const rekeyCt = rvb1(newIk, pageRef, rekeySalt, unrvb1(ik, pageRef, cts['short text, hnote page drawing'].ct))
  return {
    ...meta,
    description:
      'SPEC.md §7. Plaintext is `hex` or `pattern_len` (byte j = j mod 251). Ciphertexts above 116 bytes are pinned by length + SHA-256. Negative vectors either carry `ciphertext_hex` or name a `base` vector plus an optional `mutation` of its ciphertext: flip_byte{offset,mask}, truncate{length}, swap_chunks{a,b} (chunks are the 1 MiB + 16 B segments after the 36-byte header); `ref` overrides the base ref.',
    item_key_hex: hex(ik),
    chunk_size: MiB,
    vectors,
    negative: [
      neg('flipped tag of the only chunk', { base: '1 byte', mutation: { op: 'flip_byte', offset: 52, mask: 1 } }, 'decrypt_failed'),
      neg('flipped byte in chunk 0 of 5', { base: '5 MiB', mutation: { op: 'flip_byte', offset: 136, mask: 0x80 } }, 'decrypt_failed'),
      neg('flipped salt', { base: 'short text, hnote page drawing', mutation: { op: 'flip_byte', offset: 4, mask: 1 } }, 'decrypt_failed'),
      neg('truncated inside the last chunk', { base: '5 MiB', mutation: { op: 'truncate', length: 36 + 4 * SEG + 100 } }, 'decrypt_failed'),
      neg('last chunk cut down to an empty chunk', { base: '1 MiB + 1', mutation: { op: 'truncate', length: 36 + SEG + 16 } }, 'malformed'),
      neg('truncated at a chunk boundary (last chunk dropped)', { base: '5 MiB', mutation: { op: 'truncate', length: 36 + 4 * SEG } }, 'decrypt_failed'),
      neg('final chunk shorter than a tag', { base: '1 MiB + 1', mutation: { op: 'truncate', length: 36 + SEG + 15 } }, 'malformed'),
      neg('header only', { base: 'empty', mutation: { op: 'truncate', length: 36 } }, 'malformed'),
      neg('3 bytes', { base: 'empty', mutation: { op: 'truncate', length: 3 } }, 'malformed'),
      neg('reordered chunks 1 and 2', { base: '5 MiB', mutation: { op: 'swap_chunks', a: 1, b: 2 } }, 'decrypt_failed'),
      neg('missing last flag (only chunk sealed with flag 0)', { ref: fileRef, ciphertext_hex: hex(noLastFlag) }, 'decrypt_failed'),
      neg('wrong blob kind (drawing opened as preview)', { base: 'short text, hnote page drawing', ref: { ...pageRef, kind: 'preview' } }, 'decrypt_failed'),
      neg('wrong blob id (another page)', { base: 'short text, hnote page drawing', ref: { ...pageRef, blobId: NOTE2 } }, 'decrypt_failed'),
      neg('legacy PNG is not RVB1', { ref: fileRef, ciphertext_hex: '89504e470d0a1a0a0000000d49484452' }, 'malformed'),
      neg('invalid_argument: notes have no blobs', { base: '1 byte', ref: { ...fileRef, type: 'note' } }, 'invalid_argument'),
      neg('invalid_argument: unknown kind', { base: '1 byte', ref: { ...fileRef, kind: 'thumbnail' } }, 'invalid_argument'),
    ],
    rekey: {
      name: 'lost a device: a page drawing re-encrypted under a new item key with a fresh salt',
      base: 'short text, hnote page drawing',
      ref: pageRef,
      old_ik_hex: hex(ik),
      new_ik_hex: hex(newIk),
      salt_hex: hex(rekeySalt),
      ciphertext_hex: hex(rekeyCt),
      old_key_error: computeError('decrypt_failed', () => unrvb1(ik, pageRef, rekeyCt)),
    },
    key_check: [
      keyCheck('5 MiB: header + first chunk open under the right key', '5 MiB', ik, 'ok'),
      keyCheck('5 MiB under another item key', '5 MiB', newIk, 'decrypt_failed'),
      keyCheck('exactly 1 MiB: the whole blob is the head', 'exactly 1 MiB', ik, 'ok'),
      keyCheck('1 byte under another item key', '1 byte', newIk, 'decrypt_failed'),
      keyCheck('5 MiB with a flipped first-chunk byte', '5 MiB', ik, 'decrypt_failed', { op: 'flip_byte', offset: 136, mask: 1 }),
    ],
    encrypt_errors: [
      {
        name: 'encrypting with an item key retired by a re-key',
        ref: fileRef,
        ik_hex: hex(ik),
        retired_fingerprints: [fpIk(ik)],
        error: computeError('retired_item_key', () => encryptRefusal(ik, [fpIk(ik)], fileRef)),
      },
    ],
  }
}

function setupQr() {
  const fmt = (name, server, token) => ({ name, server, token, secret_key: SK, qr: formatQr(server, token, SK) })
  const main = fmt('main', 'https://raven.example.com', 'tok_3f9a!*~(x) y/z+=')
  const ok = (name, input) => ({ name, input, ...parseQr(input) })
  const bad = (name, input, expected) => ({ name, input, error: computeError(expected, () => parseQr(input)) })
  const fmtBad = (name, server, expected) => ({ name, server, token: 't', secret_key: SK, error: computeError(expected, () => formatQr(server, 't', SK)) })
  const q = (server, token = 't', sk = SK) => `raven-setup:v1?server=${pctEnc(server)}&token=${pctEnc(token)}&sk=${sk}`
  return {
    ...meta,
    description: 'SPEC.md §8 (plan D9): server + API token + Secret Key, never the password. https only, http just for loopback hosts.',
    format: [
      main,
      fmt('loopback http, empty token', 'http://127.0.0.1:8080', ''),
      fmt('https with port and path', 'https://raven.example.com:8443/api', 'x'),
      fmt('non-ASCII token is UTF-8 percent-encoded', 'https://raven.example.com', 'tökén'),
    ],
    format_errors: [
      fmtBad('http to a remote host', 'http://raven.example.com', 'insecure_server'),
      fmtBad('not a URL', 'raven.example.com', 'invalid_argument'),
    ],
    parse: [
      ok('canonical', main.qr),
      ok('fields in another order, lower-case Secret Key, %20 and lower-case hex', `raven-setup:v1?sk=${SK.toLowerCase()}&token=${encodeURIComponent(main.token).toLowerCase()}&server=${encodeURIComponent(main.server)}`),
      ok('unknown fields are ignored', main.qr + '&future=1'),
      ok('+ is a literal plus, not a space', q('https://raven.example.com', 'a+b')),
      ok('http to localhost', q('http://localhost:5173')),
      ok('http to 127.0.0.0/8', q('http://127.1.2.3')),
      ok('http to [::1]', q('http://[::1]:8080')),
      ok('upper-case host is still loopback', q('http://LOCALHOST')),
      bad('unknown version', main.qr.replace('v1?', 'v2?'), 'unsupported_version'),
      bad('not a setup code', 'https://raven.example.com', 'malformed'),
      bad('missing token', `raven-setup:v1?server=${pctEnc(main.server)}&sk=${SK}`, 'malformed'),
      bad('duplicate field', main.qr + '&token=again', 'malformed'),
      bad('duplicate sk', main.qr + '&sk=' + SK, 'malformed'),
      bad('duplicate unknown field', main.qr + '&future=1&future=2', 'malformed'),
      bad('field without =', main.qr + '&junk', 'malformed'),
      bad('bad percent-encoding', `raven-setup:v1?server=${pctEnc(main.server)}&token=%zz&sk=${SK}`, 'malformed'),
      bad('percent-encoding that is not UTF-8', `raven-setup:v1?server=${pctEnc(main.server)}&token=%E9&sk=${SK}`, 'malformed'),
      bad('ftp server', q('ftp://raven.example.com'), 'malformed'),
      bad('server with user info', q('https://user@raven.example.com'), 'malformed'),
      bad('server with a space', q('https://raven example.com'), 'malformed'),
      bad('http to a remote host', q('http://raven.example.com'), 'insecure_server'),
      bad('http to a private LAN address', q('http://192.168.1.10:8080'), 'insecure_server'),
      bad('http to 127.0.0.256', q('http://127.0.0.256'), 'insecure_server'),
      bad('bad Secret Key checksum', main.qr.slice(0, -1) + (main.qr.endsWith('0') ? '1' : '0'), 'bad_secret_key'),
      bad('empty Secret Key', q('https://raven.example.com', 't', ''), 'bad_secret_key'),
    ],
  }
}

function ledger() {
  const env = envelopes()
  const r = env.rekey
  const ledgerObj = {
    format: 1,
    rekeyKid: 3,
    retiredKids: [1],
    declaredEmpty: false,
    items: {
      [`note:${NOTE}`]: {
        type: 'note',
        id: NOTE,
        state: 'sealed',
        keySources: [r.input],
        oldIkFps: [r.old_ik_fingerprint],
        blobs: [{ ref: { type: 'file', itemId: FILE, blobId: FILE, kind: 'original' }, state: 'pending' }],
        newEnvelopes: r.output,
        newIkFp: r.new_ik_fingerprint,
      },
    },
  }
  const parseLedgerG = (t) => {
    const l = strictJson(t, 'malformed')
    if (l === null || typeof l !== 'object' || Array.isArray(l)) err('malformed')
    if (l.format !== 1) err(isInt(l.format) ? 'unsupported_version' : 'malformed')
    if (!isInt(l.rekeyKid) || !Array.isArray(l.retiredKids) || !l.retiredKids.every(isInt) || typeof l.declaredEmpty !== 'boolean' || !isPlainObj(l.items)) err('malformed')
    if (l.declaredEmpty === true && Object.keys(l.items).length > 0) err('malformed')
    for (const [k, j] of Object.entries(l.items)) {
      if (!isPlainObj(j) || k !== `${j.type}:${j.id}`) err('malformed')
      if (!['pending', 'sealed', 'pushed', 'done', 'gone'].includes(j.state)) err('malformed')
      if (!Array.isArray(j.keySources) || !Array.isArray(j.oldIkFps) || !Array.isArray(j.blobs)) err('malformed')
      for (const b of j.blobs) if (!isPlainObj(b) || !isPlainObj(b.ref) || !['pending', 'uploaded', 'confirmed'].includes(b.state)) err('malformed')
    }
    return l
  }
  const text = JSON.stringify(ledgerObj)
  parseLedgerG(text)
  const bad = (name, t, expected) => ({ name, text: t, error: computeError(expected, () => parseLedgerG(t)) })
  const itemKey = `"note:${NOTE}":{`
  return {
    ...meta,
    description:
      'SPEC.md §5.7.3 (normative ledger JSON), §5.7.4 (declared-empty vaults) and §1 (strict JSON). `ok`: a ledger an implementation must read; restoring it marks `retired_fingerprints` as retired item keys in the vault. `errors`: ledgers it must refuse. `begin`: beginRekey with a snapshot of `snapshot_count` items (any ids), `local_item_count` and `declare_empty`, on the keyset.json rekey_from keyset. `completion`: verifyRekeyComplete over `pull` with the ledger parsed from `ledger`, vault = envelope.json rekey_vault.',
    ok: [{ name: 'a sealed note with a pending blob (the envelope.json rekey vector)', text, retired_fingerprints: [r.old_ik_fingerprint] }],
    errors: [
      bad('duplicate top-level member "format"', text.slice(0, -1) + ',"format":1}', 'malformed'),
      bad('duplicate "state" inside an item', text.replace(itemKey, itemKey + '"state":"done",'), 'malformed'),
      bad('duplicate item key', text.slice(0, -2) + ',' + JSON.stringify(`note:${NOTE}`) + ':' + JSON.stringify(ledgerObj.items[`note:${NOTE}`]) + '}}', 'malformed'),
      bad('format 2', text.replace('"format":1', '"format":2'), 'unsupported_version'),
      bad('format as a string', text.replace('"format":1', '"format":"1"'), 'malformed'),
      bad('item key does not match type:id', text.replace(`"note:${NOTE}":`, `"note:${NOTE2}":`), 'malformed'),
      bad('rekeyKid written 3.0', text.replace('"rekeyKid":3', '"rekeyKid":3.0'), 'malformed'),
      bad('format written 1e0', text.replace('"format":1', '"format":1e0'), 'malformed'),
      bad('retiredKids entry written 1.0', text.replace('"retiredKids":[1]', '"retiredKids":[1.0]'), 'malformed'),
      bad('lone surrogate escape in an item id', text.replace(`"id":"${NOTE}"`, `"id":"\\ud800"`), 'malformed'),
      bad('unknown item state', text.replace('"state":"sealed"', '"state":"finished"'), 'malformed'),
      bad('declaredEmpty missing', text.replace('"declaredEmpty":false,', ''), 'malformed'),
      bad('declaredEmpty not a boolean', text.replace('"declaredEmpty":false', '"declaredEmpty":0'), 'malformed'),
      bad('declared empty but has items', text.replace('"declaredEmpty":false', '"declaredEmpty":true'), 'malformed'),
    ],
    begin: (() => {
      // §5.7.4: only an empty snapshot + an empty local store + the owner's confirmation make a declared-empty ledger
      const beginG = (snapshotCount, localItemCount, declareEmpty) => {
        if (declareEmpty && (snapshotCount > 0 || localItemCount > 0)) err('invalid_argument')
        return { declaredEmpty: declareEmpty }
      }
      const ok = (name, sc, lc, de) => ({ name, snapshot_count: sc, local_item_count: lc, declare_empty: de, result: beginG(sc, lc, de) })
      const bad = (name, sc, lc, de) => ({ name, snapshot_count: sc, local_item_count: lc, declare_empty: de, error: computeError('invalid_argument', () => beginG(sc, lc, de)) })
      return [
        ok('empty vault, owner declares it empty', 0, 0, true),
        ok('empty snapshot, not declared', 0, 0, false),
        ok('ordinary vault', 2, 2, false),
        bad('declaring empty while the server lists items', 1, 0, true),
        bad('declaring empty while this device holds items (a withholding server)', 0, 5, true),
      ]
    })(),
    completion: (() => {
      // §5.7.4 step 5 over a pull; vault = envelope.json rekey_vault (kid 1 retired, kid 3 active)
      const rv = { keys: { 1: fixed('vault key 1', 32), 3: fixed('vault key 3 after a lost device', 32) }, retired: [1] }
      const completionG = (l, pull) => {
        let problems = 0
        for (const p of pull) {
          const kids = Object.entries(p.envelopes).map(([f, e]) => openEnv(rv, p.type, p.id, f, e).kid)
          if (kids.some((k) => l.retiredKids.includes(k))) problems++
        }
        if (Object.keys(l.items).length === 0 && !l.declaredEmpty) problems++
        if (l.declaredEmpty && pull.length > 0) problems++
        return { complete: problems === 0, problems_count: problems }
      }
      const emptyLedger = (declaredEmpty) => JSON.stringify({ format: 1, rekeyKid: 3, retiredKids: [1], declaredEmpty, items: {} })
      const c = (name, ledgerText, pull) => ({ name, ledger: ledgerText, pull, ...completionG(JSON.parse(ledgerText), pull) })
      const fresh = [{ type: 'note', id: NOTE, envelopes: r.output }]
      const v = [
        c('declared empty and the pull is empty: complete', emptyLedger(true), []),
        c('empty snapshot NOT declared empty, empty pull: incomplete (fail closed)', emptyLedger(false), []),
        c('declared empty but the pull has an item: incomplete', emptyLedger(true), fresh),
      ]
      if (!v[0].complete || v[1].complete || v[2].complete) throw new Error('generator: completion')
      return v
    })(),
  }
}

export function buildVectors() {
  return {
    'primitives.json': primitives(),
    'password.json': password(),
    'secret-key.json': secretKey(),
    'keyset.json': keyset(),
    'envelope.json': envelopes(),
    'blob.json': blobs(),
    'setup-qr.json': setupQr(),
    'ledger.json': ledger(),
  }
}

export const serialize = (obj) => JSON.stringify(obj, null, 2) + '\n'

// self-check of the primitives against the published values before writing anything
{
  const p = primitives()
  const h = p.hkdf_sha256[0]
  if (hex(hkdfSync('sha256', unhex(h.ikm_hex), unhex(h.salt_hex), unhex(h.info_hex), h.length)) !== h.okm_hex) throw new Error('HKDF KAT')
  const k = p.pbkdf2_sha256[0]
  if (hex(pbkdf2Sync(k.password_utf8, k.salt_utf8, k.iterations, k.length, 'sha256')) !== k.dk_hex) throw new Error('PBKDF2 KAT')
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const check = process.argv.includes('--check')
  let stale = 0
  for (const [file, obj] of Object.entries(buildVectors())) {
    const path = join(DIR, file)
    const text = serialize(obj)
    if (check) {
      let cur = ''
      try {
        cur = readFileSync(path, 'utf8')
      } catch {}
      if (cur !== text) {
        console.error(`stale: ${file}`)
        stale++
      }
    } else {
      writeFileSync(path, text)
      console.log(`wrote ${file}`)
    }
  }
  process.exit(stale ? 1 : 0)
}
