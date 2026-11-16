// Cross-language round trips: each of TypeScript, Rust and Swift encrypts with real randomness
// (a keyset with a rotation, note / file / notebook envelopes, RVB1 blobs, a setup QR, then a
// full lost-device re-key through the ledger) and the other two decrypt and verify everything.
//
// Bundle (JSON, produced by `{"op":"produce"}`):
//   { producer, password, secret_key, keyset,                       ← kid 1 + kid 2 (rotated)
//     items: [{ type, id, fields: [{ field, plaintext, envelope }],
//               blobs: [{ ref, b64, plain_sha256, plain_len }] }],  ← note @ kid 1, file + hnote @ kid 2
//     setup_qr: { qr, server, token },
//     rekey: { password, secret_key, keyset,                        ← kids 1, 2 retired, kid 3 active
//              items: [...same shape, new item keys...], ledger } }  ← the TS ledger JSON shape
// A consumer (`{"op":"consume","bundle":…}`) unlocks both keysets, opens every field (byte-equal
// plaintext, mustRekey only for the old envelopes under the re-keyed keyset), decrypts every blob
// whole and streamed, checks §7.4, re-formats the setup QR byte for byte, refuses the old item
// keys (retired_item_key), restores the ledger, gets a complete step-5 report, drops the retired
// kids and sees unknown_kid / keyset_rollback afterwards.
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { fileURLToPath } from 'node:url'
import { beforeAll, describe, expect, test } from 'vitest'
import {
  advanceProgress,
  blobKeyCheckLength,
  blobStep,
  beginRekey,
  checkBlobKey,
  confirmBlob,
  createKeyset,
  CryptoError,
  decodeFileMeta,
  decryptBlob,
  dropRetiredKeys,
  encodeFileMeta,
  encryptBlob,
  finishItem,
  formatSecretKey,
  formatSetupQr,
  generateSecretKey,
  newItemKey,
  NO_PROGRESS,
  onFieldsPushed,
  openField,
  parseKeyset,
  parseSecretKey,
  parseSetupQr,
  prepareItem,
  rekeyKeyset,
  restoreLedger,
  rotateVaultKey,
  sealField,
  unlockKeyset,
  verifyRekeyComplete,
  type BlobRef,
  type FieldName,
  type ItemType,
} from '../../../notesEngine/src/crypto/index'
import { fromBase64, toBase64 } from '../../../notesEngine/src/crypto/bytes'

type Any = any // eslint-disable-line @typescript-eslint/no-explicit-any
const here = (p: string) => fileURLToPath(new URL(p, import.meta.url))
const RUST_DIR = here('..')
const SWIFT_DIR = here('../../swift')
const BIN = {
  rust: here('../target/release/examples/cross'),
  swift: here('../../swift/.build/release/ravencrypto-cross'),
}
const sha = (b: Uint8Array) => createHash('sha256').update(b).digest('hex')
const random = (n: number) => {
  const b = new Uint8Array(n)
  for (let i = 0; i < n; i += 65536) crypto.getRandomValues(b.subarray(i, Math.min(n, i + 65536)))
  return b
}

function run(lang: 'rust' | 'swift', req: unknown): Any {
  const r = spawnSync(BIN[lang], { input: JSON.stringify(req), maxBuffer: 256 * 1024 * 1024, encoding: 'utf8' })
  if (r.status !== 0) throw new Error(`${lang} exited ${r.status}: ${r.stderr}`)
  const out = JSON.parse(r.stdout)
  if (out.error) throw new Error(`${lang}: ${out.error}`)
  return out
}

// --- TypeScript producer --------------------------------------------------------------

type Item = { type: ItemType; id: string; fields: { field: FieldName; plaintext: string; envelope: string }[]; blobs: { ref: BlobRef; data: Uint8Array; plain: Uint8Array }[] }
const itemJson = (it: Item) => ({
  type: it.type,
  id: it.id,
  fields: it.fields,
  blobs: it.blobs.map((b) => ({ ref: b.ref, b64: toBase64(b.data), plain_sha256: sha(b.plain), plain_len: b.plain.length })),
})

async function produceTs(): Promise<Any> {
  const P = 'typescript'
  const pw = `${P} pässwörd 🐦‍⬛`
  const sk = generateSecretKey()
  const setup = await createKeyset(pw, sk, 'encrypted')
  const rot = await rotateVaultKey(setup.keyset, pw, sk, NO_PROGRESS)
  const n = crypto.randomUUID()
  const f = crypto.randomUUID()
  const h = crypto.randomUUID().toUpperCase()
  const page = crypto.randomUUID()
  const [ikn, ikf, ikh] = [newItemKey(), newItemKey(), newItemKey()]
  const title = `${P}: Grüße 🐦‍⬛ \u{FEFF}`
  const content = `---\ntags: [${P}]\n---\n# heading\n\nsee [[other]] \u2028 e\u0301\n`
  const meta = encodeFileMeta({ name: `\u{FEFF}${P} plan "v2".pdf`, mime: 'application/pdf', ext: 'pdf' })
  const fplain = random((1 << 20) + 3)
  const dplain = random(5000)
  const fref: BlobRef = { type: 'file', itemId: f, blobId: f, kind: 'original' }
  const dref: BlobRef = { type: 'hnote', itemId: h, blobId: page, kind: 'drawing' }
  const pref: BlobRef = { type: 'hnote', itemId: h, blobId: page, kind: 'preview' }
  const N = { type: 'note' as const, id: n }
  const F = { type: 'file' as const, id: f }
  const H = { type: 'hnote' as const, id: h }
  const items: Item[] = [
    {
      ...N,
      fields: [
        { field: 'title', plaintext: title, envelope: await sealField(setup.vault, N, 'title', title, ikn) },
        { field: 'content', plaintext: content, envelope: await sealField(setup.vault, N, 'content', content, ikn) },
      ],
      blobs: [],
    },
    { ...F, fields: [{ field: 'meta', plaintext: meta, envelope: await sealField(rot.vault, F, 'meta', meta, ikf) }], blobs: [{ ref: fref, data: await encryptBlob(rot.vault, ikf, fref, fplain), plain: fplain }] },
    {
      ...H,
      fields: [{ field: 'title', plaintext: 'sketches ✏️', envelope: await sealField(rot.vault, H, 'title', 'sketches ✏️', ikh) }],
      blobs: [
        { ref: dref, data: await encryptBlob(rot.vault, ikh, dref, dplain), plain: dplain },
        { ref: pref, data: await encryptBlob(rot.vault, ikh, pref, new Uint8Array(0)), plain: new Uint8Array(0) },
      ],
    },
  ]
  const server = 'https://raven.example.com:8443/api'
  const token = `tok ${P} !*'()+=/ö`
  const qr = await formatSetupQr({ server, token, secretKey: sk })

  const pw2 = `${P} new password`
  const sk2 = generateSecretKey(sk.accountId)
  const re = await rekeyKeyset(rot.keyset, pw, sk, pw2, sk2, NO_PROGRESS)
  const ledger = beginRekey(re.keyset, items.map((it) => ({ item: { type: it.type, id: it.id }, blobs: it.blobs.map((b) => b.ref) })), {
    localItemCount: items.length,
    declareEmpty: false,
  })
  const newItems: Item[] = []
  for (const it of items) {
    const ref = { type: it.type, id: it.id }
    const j = await prepareItem(re.vault, ledger, ref, Object.fromEntries(it.fields.map((x) => [x.field, x.envelope])))
    onFieldsPushed(ledger, ref)
    const blobs = []
    for (const b of it.blobs) {
      const up = (await blobStep(re.vault, ledger, ref, b.ref, b.data))!
      await confirmBlob(re.vault, ledger, ref, b.ref, up)
      blobs.push({ ref: b.ref, data: up, plain: b.plain })
    }
    finishItem(ledger, ref)
    newItems.push({ ...ref, fields: it.fields.map((x) => ({ ...x, envelope: j.newEnvelopes![x.field]! })), blobs })
  }
  return {
    producer: P,
    password: pw,
    secret_key: await formatSecretKey(sk),
    keyset: rot.keyset,
    items: items.map(itemJson),
    setup_qr: { qr, server, token },
    rekey: { password: pw2, secret_key: await formatSecretKey(sk2), keyset: re.keyset, items: newItems.map(itemJson), ledger },
  }
}

// --- TypeScript consumer --------------------------------------------------------------

async function codeOf(p: Promise<unknown>): Promise<string> {
  try {
    await p
    return 'no error'
  } catch (e) {
    return e instanceof CryptoError ? e.code : String(e)
  }
}

async function consumeTs(b: Any): Promise<{ ok: boolean; checks: number; failures: string[] }> {
  const failures: string[] = []
  let checks = 0
  const ok = (label: string, cond: boolean) => {
    checks++
    if (!cond) failures.push(label)
  }
  const check = async <T>(label: string, p: Promise<T> | (() => T)): Promise<T | undefined> => {
    checks++
    try {
      return await (typeof p === 'function' ? p() : p)
    } catch (e) {
      failures.push(`${label}: ${(e as Error).message}`)
      return undefined
    }
  }
  const items = async (vault: Any, list: Any[], label: string, mustRekey: boolean) => {
    const keys: (Uint8Array | undefined)[] = []
    for (const it of list) {
      const ref = { type: it.type, id: it.id }
      let ik: Uint8Array | undefined
      for (const fv of it.fields) {
        const l = `${label} ${it.type}:${it.id} ${fv.field}`
        const o = await check(l, openField(vault, ref, fv.field, fv.envelope))
        if (!o) continue
        ok(`${l} plaintext`, o.plaintext === fv.plaintext)
        ok(`${l} mustRekey ${mustRekey}`, o.mustRekey === mustRekey)
        if (fv.field === 'meta') await check(`${l} meta`, () => decodeFileMeta(o.plaintext))
        ik = o.ik
      }
      for (const bv of it.blobs) {
        if (!ik) continue
        const data = fromBase64(bv.b64)
        const l = `${label} blob ${bv.ref.kind}/${bv.ref.blobId}`
        const p = await check(l, decryptBlob(ik, bv.ref, data))
        if (p) ok(`${l} sha256`, sha(p) === bv.plain_sha256 && p.length === bv.plain_len)
        await check(`${l} key check`, checkBlobKey(ik, bv.ref, data.subarray(0, blobKeyCheckLength(data.length)), data.length))
      }
      keys.push(ik)
    }
    return keys
  }

  const sk = await check('secret key', parseSecretKey(b.secret_key))
  if (!sk) return { ok: false, checks, failures }
  const unlocked = await check('unlock', unlockKeyset(b.keyset, b.password, sk, NO_PROGRESS))
  if (!unlocked) return { ok: false, checks, failures }
  await items(unlocked.vault, b.items, 'items', false)
  const p = await check('setup qr', parseSetupQr(b.setup_qr.qr))
  if (p) {
    ok('setup qr fields', p.server === b.setup_qr.server && p.token === b.setup_qr.token && (await formatSecretKey(p.secretKey)) === b.secret_key)
    ok('setup qr re-format is byte-identical', (await formatSetupQr(p)) === b.setup_qr.qr)
  }

  const r = b.rekey
  const sk2 = await check('rekey secret key', parseSecretKey(r.secret_key))
  if (!sk2) return { ok: false, checks, failures }
  ok('old secrets no longer unlock', (await codeOf(unlockKeyset(r.keyset, b.password, sk, NO_PROGRESS))) !== 'no error')
  const v = (await check('rekey unlock', unlockKeyset(r.keyset, r.password, sk2, NO_PROGRESS)))?.vault
  if (!v) return { ok: false, checks, failures }
  const oldKeys = await items(v, b.items, 'old under rekey', true)
  for (const [i, it] of b.items.entries()) {
    const k = oldKeys[i]
    if (!k) continue
    const field = it.fields[0].field
    ok(`old key of ${it.id} refused`, (await codeOf(sealField(v, { type: it.type, id: it.id }, field, 'x', k))) === 'retired_item_key')
  }
  await items(v, r.items, 'rekeyed', false)
  const fresh = (await unlockKeyset(r.keyset, r.password, sk2, NO_PROGRESS)).vault
  const ledger = restoreLedger(fresh, JSON.stringify(r.ledger)) // from the persisted JSON text, strictly
  const pull = r.items.map((it: Any) => ({
    item: { type: it.type, id: it.id },
    envelopes: Object.fromEntries(it.fields.map((x: Any) => [x.field, x.envelope])),
    blobs: it.blobs.map((bv: Any) => {
      const d = fromBase64(bv.b64)
      return { ref: bv.ref, head: d.subarray(0, blobKeyCheckLength(d.length)), length: d.length }
    }),
  }))
  const report = await verifyRekeyComplete(fresh, ledger, pull)
  ok(`step 5 complete: ${report.problems.join('; ')}`, report.complete)
  const done = await check('drop retired', () => dropRetiredKeys(r.keyset, report, NO_PROGRESS))
  if (done) {
    const prog = advanceProgress(NO_PROGRESS, parseKeyset(r.keyset), fresh, [])
    const after = (await check('unlock after drop', unlockKeyset(done, r.password, sk2, prog)))?.vault
    if (after) {
      const it = b.items[0]
      ok('old envelope after the drop is unknown_kid', (await codeOf(openField(after, { type: it.type, id: it.id }, it.fields[0].field, it.fields[0].envelope))) === 'unknown_kid')
      const p2 = advanceProgress(prog, parseKeyset(done), after, [])
      ok('pre-re-key keyset is a rollback', (await codeOf(unlockKeyset(b.keyset, b.password, sk, p2))) === 'keyset_rollback')
    }
  }
  return { ok: failures.length === 0, checks, failures }
}

// --- the matrix ---------------------------------------------------------------------------

const LANGS = ['typescript', 'rust', 'swift'] as const
type Lang = (typeof LANGS)[number]
const bundles = new Map<Lang, Any>()

function build(cmd: string, args: string[], cwd: string) {
  const r = spawnSync(cmd, args, { cwd, encoding: 'utf8' })
  if (r.status !== 0) throw new Error(`${cmd} ${args.join(' ')} failed (${r.status}):\n${r.stderr}`)
}

beforeAll(async () => {
  build('cargo', ['build', '--release', '--example', 'cross'], RUST_DIR)
  build('swift', ['build', '-c', 'release', '--product', 'ravencrypto-cross'], SWIFT_DIR)
  bundles.set('typescript', await produceTs())
  bundles.set('rust', run('rust', { op: 'produce' }))
  bundles.set('swift', run('swift', { op: 'produce' }))
})

describe('cross-language: each language encrypts, the other two decrypt', () => {
  for (const producer of LANGS) {
    for (const consumer of LANGS) {
      if (producer === consumer) continue
      test(`${producer} → ${consumer}`, async () => {
        const bundle = bundles.get(producer)
        expect(bundle.producer).toBe(producer)
        const res = consumer === 'typescript' ? await consumeTs(bundle) : run(consumer, { op: 'consume', bundle })
        console.log(`[cross] ${producer} → ${consumer}: ${res.checks} checks, ${res.failures.length} failures`)
        expect(res.failures).toEqual([])
        expect(res.ok).toBe(true)
        expect(res.checks).toBeGreaterThan(80)
      })
    }
  }
  test('every language also consumes its own bundle', async () => {
    expect((await consumeTs(bundles.get('typescript'))).failures).toEqual([])
    expect(run('rust', { op: 'consume', bundle: bundles.get('rust') }).failures).toEqual([])
    expect(run('swift', { op: 'consume', bundle: bundles.get('swift') }).failures).toEqual([])
  })
  test('bundles carry the same JSON shapes (keyset and ledger keys)', () => {
    const shape = (o: Any) => Object.keys(o).sort().join(',')
    const [t, r, s] = LANGS.map((l) => bundles.get(l))
    expect(shape(r.keyset)).toBe(shape(t.keyset))
    expect(shape(s.keyset)).toBe(shape(t.keyset))
    expect(shape(r.rekey.ledger)).toBe(shape(t.rekey.ledger))
    expect(shape(s.rekey.ledger)).toBe(shape(t.rekey.ledger))
    const job = (b: Any) => shape(Object.values(b.rekey.ledger.items)[0] as Any)
    expect(job(r)).toBe(job(t))
    expect(job(s)).toBe(job(t))
  })
})
