#!/usr/bin/env node
// Writes shared/crypto/vectors/*.json from fixed inputs.
//
// This is a SECOND implementation of SPEC.md, written against node:crypto
// (OpenSSL) and deliberately sharing no code with the WebCrypto one in
// shared/notesEngine/src/crypto. The TypeScript tests must reproduce every
// value here; the Rust and Swift ports (E2) must too.
//
//   node shared/crypto/vectors/generate.mjs           # rewrite the files
//   node shared/crypto/vectors/generate.mjs --check   # exit 1 if a file would change
import { createCipheriv, createHash, hkdfSync, pbkdf2Sync } from 'node:crypto'
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const DIR = dirname(fileURLToPath(import.meta.url))
const ITER = 650000
const MiB = 1 << 20

// ---- helpers ----------------------------------------------------------------
const hex = (b) => Buffer.from(b).toString('hex')
const unhex = (h) => Buffer.from(h, 'hex')
const sha = (b) => createHash('sha256').update(b).digest()
const b64 = (b) => Buffer.from(b).toString('base64')
const b64url = (b) => Buffer.from(b).toString('base64url')
/** Deterministic "random" bytes for a label: SHA-256("raven vector|label|i") blocks. */
function fixed(label, n) {
  const out = []
  for (let i = 0; Buffer.concat(out).length < n; i++) out.push(sha(`raven vector|${label}|${i}`))
  return Buffer.concat(out).subarray(0, n)
}
const hkdf = (ikm, salt, info, n) => Buffer.from(hkdfSync('sha256', ikm, salt, Buffer.from(info, 'utf8'), n))
function gcm(key, nonce, pt, aad) {
  const c = createCipheriv('aes-256-gcm', key, nonce, { authTagLength: 16 })
  c.setAAD(Buffer.from(aad))
  return Buffer.concat([c.update(pt), c.final(), c.getAuthTag()])
}
const sealBox = (key, nonce, pt, aad) => Buffer.concat([nonce, gcm(key, nonce, pt, aad)])
/** plaintext pattern for large blobs: byte j = j mod 251 */
const pattern = (n) => {
  const b = Buffer.alloc(n)
  for (let j = 0; j < n; j++) b[j] = j % 251
  return b
}

// ---- §2.1 password preparation ----------------------------------------------
const WS = /^[\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]+|[\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]+$/gu
function prep(pw) {
  const p = pw.normalize('NFKD').replace(WS, '')
  if (!p) throw new Error('bad_password')
  return Buffer.from(p, 'utf8')
}

// ---- §3 Secret Key ----------------------------------------------------------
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
  const h = sha(Buffer.from('R1' + acct + data, 'ascii'))
  let bits = ''
  for (const x of h.subarray(0, 4)) bits += x.toString(2).padStart(8, '0')
  bits = bits.slice(0, 25)
  let s = ''
  for (let i = 0; i < 25; i += 5) s += CK[parseInt(bits.slice(i, i + 5), 2)]
  return s
}
function formatSk(acct, bytes) {
  const t = b32(bytes) + checksum(acct, b32(bytes))
  return ['R1', acct, t.slice(0, 6), t.slice(6, 11), t.slice(11, 16), t.slice(16, 21), t.slice(21, 26), t.slice(26, 31)].join('-')
}

// ---- §4 2SKD ----------------------------------------------------------------
function derive(pw, acct, skBytes, salt, iterations) {
  const prepared = prep(pw)
  const pSalt = hkdf(salt, Buffer.from(acct), 'raven 2skd v1 salt', 32)
  const p = pbkdf2Sync(prepared, pSalt, iterations, 32, 'sha256')
  const s = hkdf(skBytes, Buffer.from(acct), 'raven 2skd v1 secret key', 32)
  const auk = Buffer.alloc(32)
  for (let i = 0; i < 32; i++) auk[i] = p[i] ^ s[i]
  return { prepared, pSalt, p, s, auk }
}

// ---- §6 envelope ------------------------------------------------------------
function envelope(vk, kid, type, id, field, ik, ikNonce, nonce, plaintext, version = 1) {
  const wrapped = sealBox(vk, ikNonce, ik, `raven ik v1|${type}|${id}|${kid}`)
  const body = sealBox(ik, nonce, Buffer.from(plaintext, 'utf8'), `raven field v1|${type}|${id}|${field}|${kid}`)
  return 'rv1:' + b64url(Buffer.concat([Buffer.from([version, kid >> 8, kid & 255]), wrapped, body]))
}
const decodeEnv = (e) => Buffer.from(e.slice(4), 'base64url')
const encodeEnv = (b) => 'rv1:' + b64url(b)

// ---- §7 RVB1 ----------------------------------------------------------------
function chunkNonce(i, last) {
  const n = Buffer.alloc(12)
  n.writeUIntBE(i, 5, 6) // counter fits in 48 bits; bytes 0..4 stay zero
  n[11] = last ? 1 : 0
  return n
}
function rvb1(ik, ref, salt, plain, { forceLastFlag } = {}) {
  const key = hkdf(ik, salt, `raven blob v1|${ref.type}|${ref.itemId}|${ref.blobId}|${ref.kind}`, 32)
  const n = Math.max(1, Math.ceil(plain.length / MiB))
  const parts = [Buffer.from('RVB1'), salt]
  for (let i = 0; i < n; i++) {
    const last = forceLastFlag !== undefined && i === n - 1 ? forceLastFlag : i === n - 1
    parts.push(gcm(key, chunkNonce(i, last), plain.subarray(i * MiB, (i + 1) * MiB), Buffer.alloc(0)))
  }
  return Buffer.concat(parts)
}

// ---- §8 setup QR ------------------------------------------------------------
const pct = (s) => encodeURIComponent(s).replace(/[!'()*]/g, (c) => '%' + c.charCodeAt(0).toString(16).toUpperCase())

// =============================================================================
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
const PASSWORD = 'correct horse battery staple'
const meta = { generator: 'shared/crypto/vectors/generate.mjs (node:crypto)', spec: 'shared/crypto/SPEC.md' }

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
        okm_hex: hex(hkdfSync('sha256', unhex('0b'.repeat(22)), unhex('000102030405060708090a0b0c'), unhex('f0f1f2f3f4f5f6f7f8f9'), 42)),
      },
    ],
    pbkdf2_sha256: [
      { name: 'RFC 7914 §11', password_utf8: 'passwd', salt_utf8: 'salt', iterations: 1, length: 64, dk_hex: hex(pbkdf2Sync('passwd', 'salt', 1, 64, 'sha256')) },
    ],
  }
}

function password() {
  const ok = (name, input) => ({ name, input, prepared_hex: hex(prep(input)) })
  return {
    ...meta,
    description: 'SPEC.md §2.1: NFKD, trim Unicode White_Space at both ends, UTF-8.',
    vectors: [
      ok('ascii unchanged', PASSWORD),
      ok('surrounding spaces, tab and newline trimmed', ' \t correct horse \n'),
      ok('inner spaces kept', 'a  b'),
      ok('precomposed ä decomposes', 'p\u00e4ssw\u00f6rd'),
      ok('already decomposed stays', 'pa\u0308ssword'),
      ok('full-width letters fold', '\uff50\uff41\uff53\uff53'),
      ok('ligature fi folds', '\ufb01sh'),
      ok('no-break and ideographic spaces trimmed', '\u00a0x\u3000'),
      ok('emoji kept', 'raven \u{1f426}\u200d\u2b1b'),
      { name: 'empty', input: '', error: 'bad_password' },
      { name: 'only whitespace', input: ' \u2003\n', error: 'bad_password' },
    ],
  }
}

function secretKey() {
  const f = (name, acct, label) => {
    const bytes = label === 'zero' ? Buffer.alloc(16) : label === 'ones' ? Buffer.alloc(16, 0xff) : fixed(label, 16)
    return { name, account_id: acct, bytes_hex: hex(bytes), formatted: formatSk(acct, bytes) }
  }
  const sk = SK
  const compact = sk.replace(/-/g, '')
  // flip one data char (keeps the alphabet, breaks the checksum)
  const badCheck = sk.slice(0, 10) + (sk[10] === '0' ? '1' : '0') + sk.slice(11)
  // last data char with non-zero padding bits (checksum recomputed, so only the padding rule rejects it)
  const data = b32(SK_BYTES)
  const badPadData = data.slice(0, 25) + CK[(CK.indexOf(data[25]) & ~3) | 1]
  const padTail = badPadData + checksum(ACCT, badPadData)
  const badPadding = ['R1', ACCT, padTail.slice(0, 6), padTail.slice(6, 11), padTail.slice(11, 16), padTail.slice(16, 21), padTail.slice(21, 26), padTail.slice(26, 31)].join('-')
  const lower = sk.toLowerCase()
  const confusable = 'R1' + sk.slice(2).replace(/0/g, 'O').replace(/1/g, 'l')
  return {
    ...meta,
    description: 'SPEC.md §3: Crockford base32 Secret Key, R1-<account>-<26 data chars>-<5 checksum chars> in groups 6-5-5-5-5-5.',
    format: [f('main vector key', ACCT, 'secret key'), f('all zero bits', ACCT2, 'zero'), f('all one bits', ACCT2, 'ones')],
    parse: [
      { name: 'canonical', input: sk, account_id: ACCT, bytes_hex: hex(SK_BYTES) },
      { name: 'lower case', input: lower, account_id: ACCT, bytes_hex: hex(SK_BYTES) },
      { name: 'no hyphens', input: compact, account_id: ACCT, bytes_hex: hex(SK_BYTES) },
      { name: 'spaces instead of hyphens', input: sk.replace(/-/g, ' '), account_id: ACCT, bytes_hex: hex(SK_BYTES) },
      { name: 'O for 0, l for 1', input: confusable, account_id: ACCT, bytes_hex: hex(SK_BYTES) },
      { name: 'bad checksum', input: badCheck, error: 'bad_secret_key' },
      { name: 'one character short', input: compact.slice(0, -1), error: 'bad_secret_key' },
      { name: 'one character long', input: compact + '0', error: 'bad_secret_key' },
      { name: 'U is not in the alphabet', input: sk.slice(0, -1) + 'U', error: 'bad_secret_key' },
      { name: 'non-zero padding bits', input: badPadding, error: 'bad_secret_key' },
      { name: 'unknown version R2', input: 'R2' + sk.slice(2), error: 'unsupported_version' },
      { name: 'no version', input: sk.slice(3), error: 'bad_secret_key' },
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
  const make = ({ pw = PASSWORD, acct = ACCT, skBytes = SK_BYTES, keys, active, state = 'migrating', extra = false }) => {
    const { auk } = derive(pw, acct, skBytes, salt, ITER)
    const ks = {
      format: 1,
      accountId: acct,
      unlock: { '2skd': { kdf: { alg: 'pbkdf2-sha256', iterations: ITER, salt: b64(salt) } } },
      vaultKeys: keys.map(({ kid, vk, nonce, createdAt }) => ({
        kid,
        createdAt,
        wrapped: { '2skd': b64(sealBox(auk, nonce, vk, `raven keyset v1|2skd|${acct}|${kid}`)) },
      })),
      activeKid: active,
      state,
      minClient: 1,
      revision: 0,
    }
    if (extra) {
      // forward compatibility (D10 room): an unlock method this version doesn't know must be ignored
      ks.unlock.recovery = { kdf: { alg: 'future-kdf', salt: b64(fixed('recovery salt', 16)) } }
      for (const e of ks.vaultKeys) e.wrapped.recovery = b64(fixed(`recovery wrap ${e.kid}`, 60))
      ks.futureField = { note: 'unknown top-level fields are ignored' }
    }
    return ks
  }
  const k1 = { kid: 1, vk: fixed('vault key 1', 32), nonce: fixed('keyset nonce 1', 12), createdAt: '2026-11-15T00:00:00.000Z' }
  const k2 = { kid: 2, vk: fixed('vault key 2', 32), nonce: fixed('keyset nonce 2', 12), createdAt: '2026-12-01T00:00:00.000Z' }
  const base = make({ keys: [k1], active: 1 })
  const rotated = make({ keys: [k1, k2], active: 2, state: 'encrypted' })
  const clone = (o) => JSON.parse(JSON.stringify(o))
  const patched = (fn) => {
    const c = clone(base)
    fn(c)
    return c
  }
  const tamperedWrap = patched((c) => {
    const w = Buffer.from(c.vaultKeys[0].wrapped['2skd'], 'base64')
    w[w.length - 1] ^= 1
    c.vaultKeys[0].wrapped['2skd'] = b64(w)
  })
  return {
    ...meta,
    description: 'SPEC.md §4 (2SKD) and §5 (keyset). `create` lists the fixed randomness createKeyset/rotateVaultKey must be given to reproduce `keyset` exactly.',
    derivation: [
      derivation('main', PASSWORD, ACCT, SK_BYTES),
      derivation('password needs preparation', ' p\u00e4ssw\u00f6rd\u3000', ACCT, SK_BYTES),
      derivation('other account id, same Secret Key bits', PASSWORD, ACCT2, SK_BYTES),
    ],
    keysets: [
      {
        name: 'one vault key (setup)',
        password: PASSWORD,
        secret_key: SK,
        create: { salt_hex: hex(salt), vault_key_hex: hex(k1.vk), nonce_hex: hex(k1.nonce), created_at: k1.createdAt, state: 'migrating' },
        keyset: base,
        vault_keys: { 1: hex(k1.vk) },
        active_kid: 1,
      },
      {
        name: 'rotated: kid 2 active, kid 1 kept',
        password: PASSWORD,
        secret_key: SK,
        rotate_from: 'one vault key (setup)',
        rotate: { vault_key_hex: hex(k2.vk), nonce_hex: hex(k2.nonce), created_at: k2.createdAt, state: 'encrypted' },
        keyset: rotated,
        vault_keys: { 1: hex(k1.vk), 2: hex(k2.vk) },
        active_kid: 2,
      },
      {
        name: 'unknown unlock method and fields are ignored (room for a recovery code, D10)',
        password: PASSWORD,
        secret_key: SK,
        keyset: make({ keys: [k1], active: 1, extra: true }),
        vault_keys: { 1: hex(k1.vk) },
        active_kid: 1,
      },
    ],
    negative: [
      { name: 'wrong password', keyset: base, password: 'correct horse battery stapler', secret_key: SK, error: 'unlock_failed' },
      { name: 'wrong Secret Key (same account)', keyset: base, password: PASSWORD, secret_key: SK_OTHER, error: 'unlock_failed' },
      { name: 'Secret Key of another account', keyset: base, password: PASSWORD, secret_key: SK_OTHER_ACCT, error: 'wrong_account' },
      { name: 'empty password', keyset: base, password: '  ', secret_key: SK, error: 'bad_password' },
      { name: 'tampered wrapped vault key', keyset: tamperedWrap, password: PASSWORD, secret_key: SK, error: 'unlock_failed' },
      {
        name: 'wrap moved to another kid',
        keyset: patched((c) => {
          c.vaultKeys[0].kid = 2
          c.activeKid = 2
        }),
        password: PASSWORD,
        secret_key: SK,
        error: 'unlock_failed',
      },
      { name: 'unknown keyset format 2', keyset: patched((c) => (c.format = 2)), password: PASSWORD, secret_key: SK, error: 'unsupported_version' },
      { name: 'unknown kdf argon2id', keyset: patched((c) => (c.unlock['2skd'].kdf.alg = 'argon2id')), password: PASSWORD, secret_key: SK, error: 'unsupported_kdf' },
      { name: 'iterations below 650000', keyset: patched((c) => (c.unlock['2skd'].kdf.iterations = 1000)), password: PASSWORD, secret_key: SK, error: 'bad_keyset' },
      { name: 'salt not 16 bytes', keyset: patched((c) => (c.unlock['2skd'].kdf.salt = b64(Buffer.alloc(8)))), password: PASSWORD, secret_key: SK, error: 'bad_keyset' },
      { name: 'activeKid not present', keyset: patched((c) => (c.activeKid = 9)), password: PASSWORD, secret_key: SK, error: 'bad_keyset' },
      { name: 'no 2skd unlock method', keyset: patched((c) => delete c.unlock['2skd']), password: PASSWORD, secret_key: SK, error: 'bad_keyset' },
      { name: 'kid 0', keyset: patched((c) => ((c.vaultKeys[0].kid = 0), (c.activeKid = 0))), password: PASSWORD, secret_key: SK, error: 'bad_keyset' },
    ],
  }
}

function envelopes() {
  const vk1 = fixed('vault key 1', 32)
  const vk2 = fixed('vault key 2', 32)
  const vks = { 1: vk1, 2: vk2 }
  const seal = (name, type, id, field, kid, label, plaintext) => {
    const ik = fixed(`ik ${label}`, 32)
    const ikNonce = fixed(`ik nonce ${name}`, 12)
    const nonce = fixed(`nonce ${name}`, 12)
    return {
      name,
      type,
      id,
      field,
      kid,
      ik_hex: hex(ik),
      ik_nonce_hex: hex(ikNonce),
      nonce_hex: hex(nonce),
      plaintext,
      envelope: envelope(vks[kid], kid, type, id, field, ik, ikNonce, nonce, plaintext),
    }
  }
  const meta0 = JSON.stringify({ name: 'Grüße – plan.pdf', mime: 'application/pdf', ext: 'pdf' })
  const seals = [
    seal('note title', 'note', NOTE, 'title', 1, 'note', 'meeting notes'),
    seal('note content', 'note', NOTE, 'content', 1, 'note', '---\ntags: [raven]\n---\n# heading\n\nsee [[other note]] and ![[file.pdf]] \u{1f426}\u200d\u2b1b\n'),
    seal('empty content', 'note', NOTE2, 'content', 1, 'note2', ''),
    seal('note title under kid 2', 'note', NOTE2, 'title', 2, 'note2', 'rotated'),
    seal('file meta', 'file', FILE, 'meta', 1, 'file', meta0),
    seal('hnote title', 'hnote', HNOTE, 'title', 2, 'hnote', 'sketches'),
  ]
  const title = seals[0]
  const content = seals[1]
  const raw = decodeEnv(title.envelope)
  const mut = (fn) => {
    const b = Buffer.from(raw)
    fn(b)
    return encodeEnv(b)
  }
  const err = (name, envelope, error, over = {}) => ({ name, type: 'note', id: NOTE, field: 'title', envelope, error, ...over })
  return {
    ...meta,
    description: 'SPEC.md §6. `vault_keys` are raw vault keys by kid (active kid 2). seal: sealField with the fixed item key and nonces must produce `envelope`; openField must return `plaintext`.',
    vault: { account_id: ACCT, active_kid: 2, vault_keys: { 1: hex(vk1), 2: hex(vk2) } },
    seal: seals,
    open_errors: [
      err('flipped tag (last byte)', mut((b) => (b[b.length - 1] ^= 1)), 'decrypt_failed'),
      err('flipped ciphertext byte', mut((b) => (b[80] ^= 0x40)), 'decrypt_failed'),
      err('flipped wrapped item key', mut((b) => (b[20] ^= 1)), 'decrypt_failed'),
      err('wrong item id', title.envelope, 'decrypt_failed', { id: NOTE2 }),
      err('wrong type (note title opened as hnote title)', title.envelope, 'decrypt_failed', { type: 'hnote' }),
      err('swapped fields (title opened as content)', title.envelope, 'decrypt_failed', { field: 'content' }),
      err('swapped fields (content opened as title)', content.envelope, 'decrypt_failed'),
      err('kid changed to another known kid', mut((b) => (b[2] = 2)), 'decrypt_failed'),
      err('kid not in the vault', mut((b) => (b[2] = 7)), 'unknown_kid'),
      err('kid 0', mut((b) => (b[2] = 0)), 'malformed'),
      err('unknown version byte 2', mut((b) => (b[0] = 2)), 'unsupported_version'),
      err('truncated to 90 bytes', encodeEnv(raw.subarray(0, 90)), 'malformed'),
      err('not base64url', title.envelope.slice(0, 50) + '+' + title.envelope.slice(51), 'malformed'),
      err('wrong prefix', 'rv2:' + title.envelope.slice(4), 'malformed'),
      err('non-canonical base64url tail', title.envelope.slice(0, -1) + nonCanonical(title.envelope), 'malformed'),
    ],
    detect: [
      { input: title.envelope, is_envelope: true },
      { input: seals[2].envelope, is_envelope: true },
      { input: 'meeting notes', is_envelope: false },
      { input: 'rv1:', is_envelope: false },
      { input: 'rv1:' + 'A'.repeat(121), is_envelope: false },
      { input: 'rv1:' + 'A'.repeat(122), is_envelope: true },
      { input: ' ' + title.envelope, is_envelope: false },
      { input: title.envelope + '\n', is_envelope: false },
      { input: 'RV1:' + title.envelope.slice(4), is_envelope: false },
    ],
  }
}
/** Replace the last char by one that decodes to the same bytes but sets a dropped bit. */
function nonCanonical(env) {
  const A = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_'
  const body = env.slice(4)
  const rest = body.length % 4
  const mask = rest === 2 ? 15 : rest === 3 ? 3 : 0
  if (!mask) throw new Error('vector needs a partial final quantum')
  return A[A.indexOf(body[body.length - 1]) | 1]
}

function blobs() {
  const ik = fixed('ik file', 32)
  const fileRef = { type: 'file', itemId: FILE, blobId: FILE, kind: 'original' }
  const pageRef = { type: 'hnote', itemId: HNOTE, blobId: PAGE, kind: 'drawing' }
  const SMALL = 64
  const v = (name, ref, plain, plainSpec) => {
    const salt = fixed(`blob salt ${name}`, 32)
    const ct = rvb1(ik, ref, salt, plain)
    const out = { name, ref, salt_hex: hex(salt), plaintext: plainSpec, plaintext_len: plain.length, ciphertext_len: ct.length, ciphertext_sha256: hex(sha(ct)) }
    if (ct.length <= 36 + SMALL + 16) out.ciphertext_hex = hex(ct)
    return out
  }
  const vectors = [
    v('empty', fileRef, Buffer.alloc(0), { hex: '' }),
    v('1 byte', fileRef, Buffer.from([0x2a]), { hex: '2a' }),
    v('short text, hnote page drawing', pageRef, Buffer.from('PencilKit drawing bytes', 'utf8'), { hex: hex(Buffer.from('PencilKit drawing bytes', 'utf8')) }),
    v('exactly 1 MiB', fileRef, pattern(MiB), { pattern_len: MiB }),
    v('1 MiB + 1', fileRef, pattern(MiB + 1), { pattern_len: MiB + 1 }),
    v('5 MiB', fileRef, pattern(5 * MiB), { pattern_len: 5 * MiB }),
  ]
  const lastFlagSalt = fixed('blob salt missing last flag', 32)
  const noLastFlag = rvb1(ik, fileRef, lastFlagSalt, Buffer.from('hello', 'utf8'), { forceLastFlag: false })
  const seg = MiB + 16
  return {
    ...meta,
    description:
      'SPEC.md §7. Plaintext is `hex` or `pattern_len` (byte j = j mod 251). Ciphertexts above 116 bytes are pinned by length + SHA-256. Negative vectors either carry full `ciphertext_hex` or name a `base` vector plus a `mutation` applied to its ciphertext: flip_byte{offset,mask}, truncate{length}, swap_chunks{a,b} (chunks are the 1 MiB + 16 B segments after the 36-byte header).',
    item_key_hex: hex(ik),
    chunk_size: MiB,
    vectors,
    negative: [
      { name: 'flipped tag of the only chunk', base: '1 byte', mutation: { op: 'flip_byte', offset: 36 + 1 + 15, mask: 1 }, error: 'decrypt_failed' },
      { name: 'flipped byte in chunk 0 of 5', base: '5 MiB', mutation: { op: 'flip_byte', offset: 36 + 100, mask: 0x80 }, error: 'decrypt_failed' },
      { name: 'flipped salt', base: 'short text, hnote page drawing', mutation: { op: 'flip_byte', offset: 4, mask: 1 }, error: 'decrypt_failed' },
      { name: 'truncated inside the last chunk', base: '5 MiB', mutation: { op: 'truncate', length: 36 + 4 * seg + 100 }, error: 'decrypt_failed' },
      { name: 'last chunk cut down to an empty chunk', base: '1 MiB + 1', mutation: { op: 'truncate', length: 36 + seg + 16 }, error: 'malformed' },
      { name: 'truncated at a chunk boundary (last chunk dropped)', base: '5 MiB', mutation: { op: 'truncate', length: 36 + 4 * seg }, error: 'decrypt_failed' },
      { name: 'final chunk shorter than a tag', base: '1 MiB + 1', mutation: { op: 'truncate', length: 36 + seg + 15 }, error: 'malformed' },
      { name: 'header only', base: 'empty', mutation: { op: 'truncate', length: 36 }, error: 'malformed' },
      { name: 'reordered chunks 1 and 2', base: '5 MiB', mutation: { op: 'swap_chunks', a: 1, b: 2 }, error: 'decrypt_failed' },
      { name: 'missing last flag (only chunk sealed with flag 0)', ref: fileRef, ciphertext_hex: hex(noLastFlag), error: 'decrypt_failed' },
      { name: 'wrong blob kind (drawing opened as preview)', base: 'short text, hnote page drawing', ref: { ...pageRef, kind: 'preview' }, error: 'decrypt_failed' },
      { name: 'wrong blob id (another page)', base: 'short text, hnote page drawing', ref: { ...pageRef, blobId: NOTE2 }, error: 'decrypt_failed' },
      { name: 'legacy PNG is not RVB1', ref: fileRef, ciphertext_hex: '89504e470d0a1a0a0000000d49484452', error: 'malformed' },
    ],
  }
}

function setupQr() {
  const f = (name, server, token) => ({ name, server, token, secret_key: SK, qr: `raven-setup:v1?server=${pct(server)}&token=${pct(token)}&sk=${SK}` })
  const main = f('main', 'https://raven.example.com', 'tok_3f9a!*~(x) y/z+=')
  return {
    ...meta,
    description: 'SPEC.md §8 (plan D9): server + API token + Secret Key. Never the password.',
    format: [main, f('loopback, empty token', 'http://127.0.0.1:8080', '')],
    parse: [
      { name: 'canonical', input: main.qr, server: main.server, token: main.token, secret_key: SK },
      {
        name: 'fields in another order, lower-case Secret Key, %20 for space',
        input: `raven-setup:v1?sk=${SK.toLowerCase()}&token=${encodeURIComponent(main.token)}&server=${encodeURIComponent(main.server)}`,
        server: main.server,
        token: main.token,
        secret_key: SK,
      },
      { name: 'unknown version', input: main.qr.replace('v1?', 'v2?'), error: 'unsupported_version' },
      { name: 'not a setup code', input: 'https://raven.example.com', error: 'malformed' },
      { name: 'missing token', input: `raven-setup:v1?server=${pct(main.server)}&sk=${SK}`, error: 'malformed' },
      { name: 'bad Secret Key checksum', input: main.qr.slice(0, -1) + (main.qr.endsWith('0') ? '1' : '0'), error: 'bad_secret_key' },
    ],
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
  }
}

export const serialize = (obj) => JSON.stringify(obj, null, 2) + '\n'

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
