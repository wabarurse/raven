// @vitest-environment node
// Every vector in shared/crypto/vectors (positive and negative), plus round
// trips and failure cases with real randomness. The vectors come from an
// independent node:crypto implementation (shared/crypto/vectors/generate.mjs);
// this suite runs the WebCrypto one against them.
import { describe, expect, test } from 'vitest'
import primitivesV from '../../../crypto/vectors/primitives.json'
import passwordV from '../../../crypto/vectors/password.json'
import secretKeyV from '../../../crypto/vectors/secret-key.json'
import keysetV from '../../../crypto/vectors/keyset.json'
import envelopeV from '../../../crypto/vectors/envelope.json'
import blobV from '../../../crypto/vectors/blob.json'
import setupQrV from '../../../crypto/vectors/setup-qr.json'
import ledgerV from '../../../crypto/vectors/ledger.json'
import * as publicIndex from './index'
import { buildVectors, serialize } from '../../../crypto/vectors/generate.mjs'
import { CryptoError } from './errors'
import { fromBase64Url, fromHex, toBase64Url, toHex, utf8 } from './bytes'
import { hkdf, pbkdf2, sha256 } from './primitives'
import { formatSecretKey, generateSecretKey, parseSecretKey, type SecretKey } from './secretKey'
import { deriveAukParts, preparePassword, PBKDF2_ITERATIONS } from './kdf'
import {
  advanceProgress,
  changeSecrets,
  checkKeysetProgress,
  createKeyset,
  createKeysetWith,
  dropRetiredKeys,
  kidsToForget,
  NO_PROGRESS,
  parseKeyset,
  rekeyKeyset,
  rekeyKeysetWith,
  rotateVaultKey,
  rotateVaultKeyWith,
  unlockKeyset,
  vaultFromRawKeys,
  type Keyset,
  type KeysetProgress,
} from './keyset'
import {
  classifyField,
  decodeFileMeta,
  encodeFileMeta,
  envelopeKid,
  isEnvelope,
  newItemKey,
  openField,
  openItemKey,
  readField,
  rekeyItem,
  rekeyItemWith,
  sealField,
  sealFieldWith,
  type FieldName,
  type ItemRef,
  type ItemType,
} from './envelope'
import { blobKeyCheckLength, checkBlobKey, CHUNK_SIZE, decryptBlob, encryptBlob, encryptBlobWith, isRvb1, rekeyBlob, rekeyBlobWith, type BlobRef } from './blob'
import {
  beginRekey,
  blobStep,
  confirmBlob,
  finishItem,
  markGone,
  oldBlobDeletable,
  onFieldsConflict,
  onFieldsConflictWith,
  onFieldsPushed,
  parseLedger,
  prepareItem,
  prepareItemWith,
  reopenItem,
  restoreLedger,
  trackBlob,
  verifyRekeyComplete,
} from './rekey'
import { formatSetupQr, parseSetupQr } from './setupQr'

type Any = any // eslint-disable-line @typescript-eslint/no-explicit-any

async function code(p: Promise<unknown> | (() => unknown)): Promise<string> {
  try {
    await (typeof p === 'function' ? p() : p)
  } catch (e) {
    if (e instanceof CryptoError) return e.code
    throw e
  }
  return 'no error'
}

const pattern = (n: number) => {
  const b = new Uint8Array(n)
  for (let j = 0; j < n; j++) b[j] = j % 251
  return b
}
const plainOf = (spec: Any) => ('hex' in spec ? fromHex(spec.hex) : pattern(spec.pattern_len))
const rawKeys = (o: Record<string, string>) => new Map(Object.entries(o).map(([k, v]) => [Number(k), fromHex(v)]))

describe('vectors are what the independent generator produces', () => {
  test('every file is byte-identical to a fresh node:crypto run', () => {
    const files: Record<string, unknown> = {
      'primitives.json': primitivesV,
      'password.json': passwordV,
      'secret-key.json': secretKeyV,
      'keyset.json': keysetV,
      'envelope.json': envelopeV,
      'blob.json': blobV,
      'setup-qr.json': setupQrV,
      'ledger.json': ledgerV,
    }
    for (const [name, obj] of Object.entries(buildVectors())) expect(serialize(files[name]), name).toBe(serialize(obj))
  })
})

describe('public API (crypto/index.ts)', () => {
  test('exports no vectors-only hook and no way to mint a completion report', () => {
    const names = Object.keys(publicIndex)
    expect(names.filter((n) => n.endsWith('With') || n === 'issueCompletion' || n === 'isIssuedCompletion')).toEqual([])
    // public writers take no fixed nonce / salt / key / kid argument, and progress / keychainKids are required
    expect(publicIndex.sealField.length).toBe(5)
    expect(publicIndex.rekeyItem.length).toBe(3)
    expect(publicIndex.encryptBlob.length).toBe(4)
    expect(publicIndex.rekeyBlob.length).toBe(5)
    expect(publicIndex.prepareItem.length).toBe(4)
    expect(publicIndex.onFieldsConflict.length).toBe(4)
    expect(publicIndex.blobStep.length).toBe(5)
    expect(publicIndex.unlockKeyset.length).toBe(4)
    expect(publicIndex.rotateVaultKey.length).toBe(4)
    expect(publicIndex.changeSecrets.length).toBe(6)
    expect(publicIndex.rekeyKeyset.length).toBe(6)
    expect(publicIndex.advanceProgress.length).toBe(4)
    expect(publicIndex.kidsToForget.length).toBe(4)
    expect(publicIndex.dropRetiredKeys.length).toBe(3)
  })
})

describe('strict JSON (§1): duplicate members are refused', () => {
  test.each(keysetV.keyset_text.ok as Any[])('keyset text: $name', async (v) => {
    const { rawKeys: raw } = await unlockKeyset(v.text, v.password, await parseSecretKey(v.secret_key), NO_PROGRESS)
    expect(Object.fromEntries([...raw].map(([k, b]) => [String(k), toHex(b)]))).toEqual(v.vault_keys)
  })
  test.each(keysetV.keyset_text.errors as Any[])('keyset text: $name', async (v) => {
    expect(await code(unlockKeyset(v.text, v.password, await parseSecretKey(v.secret_key), NO_PROGRESS))).toBe(v.error)
    expect(await code(() => parseKeyset(v.text))).toBe(v.error)
  })
  test.each(envelopeV.file_meta.ok as Any[])('file meta: $name', (v) => {
    expect(decodeFileMeta(v.plaintext)).toEqual(v.meta)
  })
  test.each(envelopeV.file_meta.errors as Any[])('file meta: $name', async (v) => {
    expect(await code(() => decodeFileMeta(v.plaintext))).toBe(v.error)
  })
  test.each(ledgerV.ok as Any[])('ledger: $name', async (v) => {
    expect(parseLedger(v.text)).toEqual(JSON.parse(v.text))
    const vault = await vaultFromRawKeys('B4VEN2', 1, new Map([[1, newItemKey()]]))
    restoreLedger(vault, v.text)
    for (const fp of v.retired_fingerprints) expect(vault.isRetiredItemKey(fp)).toBe(true)
  })
  test.each(ledgerV.errors as Any[])('ledger: $name', async (v) => {
    expect(await code(() => parseLedger(v.text))).toBe(v.error)
  })

  const rekeyedKeyset = () => parseKeyset((keysetV.keysets as Any[]).find((k) => k.rekey_from).keyset)
  test.each(ledgerV.begin as Any[])('ledger begin: $name', async (v) => {
    const snapshot = Array.from({ length: v.snapshot_count }, (_, i) => ({ item: { type: 'note' as const, id: `n${i}` }, blobs: [] }))
    const run = () => beginRekey(rekeyedKeyset(), snapshot, { localItemCount: v.local_item_count, declareEmpty: v.declare_empty })
    if (v.error) expect(await code(run)).toBe(v.error)
    else expect(run().declaredEmpty).toBe(v.result.declaredEmpty)
  })
  test.each(ledgerV.completion as Any[])('ledger completion: $name', async (v) => {
    const rv = envelopeV.rekey_vault
    const vault = await vaultFromRawKeys(rv.account_id, rv.active_kid, rawKeys(rv.vault_keys), rv.retired_kids)
    const pull = v.pull.map((p: Any) => ({ item: { type: p.type, id: p.id }, envelopes: p.envelopes }))
    const report = await verifyRekeyComplete(vault, parseLedger(v.ledger), pull)
    expect(report.complete).toBe(v.complete)
    expect(report.problems).toHaveLength(v.problems_count)
  })
})

describe('primitives (published KATs)', () => {
  test.each(primitivesV.hkdf_sha256)('$name', async (v) => {
    expect(toHex(await hkdf(fromHex(v.ikm_hex), fromHex(v.salt_hex), fromHex(v.info_hex), v.length))).toBe(v.okm_hex)
  })
  test.each(primitivesV.pbkdf2_sha256)('$name', async (v) => {
    expect(toHex(await pbkdf2(utf8(v.password_utf8), utf8(v.salt_utf8), v.iterations, v.length))).toBe(v.dk_hex)
  })
})

describe('password preparation', () => {
  test.each(passwordV.vectors as Any[])('$name', async (v) => {
    if (v.error) expect(await code(() => preparePassword(v.input))).toBe(v.error)
    else expect(toHex(preparePassword(v.input))).toBe(v.prepared_hex)
  })
})

describe('Secret Key', () => {
  test.each(secretKeyV.format)('format: $name', async (v) => {
    expect(await formatSecretKey({ accountId: v.account_id, bytes: fromHex(v.bytes_hex) })).toBe(v.formatted)
  })
  test.each(secretKeyV.parse as Any[])('parse: $name', async (v) => {
    if (v.error) return expect(await code(parseSecretKey(v.input))).toBe(v.error)
    const sk = await parseSecretKey(v.input)
    expect(sk.accountId).toBe(v.account_id)
    expect(toHex(sk.bytes)).toBe(v.bytes_hex)
  })
  test('generated keys round-trip and keep a given account id', async () => {
    for (let i = 0; i < 50; i++) {
      const sk = generateSecretKey(i % 2 ? 'B4VEN2' : undefined)
      const s = await formatSecretKey(sk)
      expect(s).toMatch(/^R1-[0-9A-HJKMNP-TV-Z]{6}-[0-9A-HJKMNP-TV-Z]{6}(-[0-9A-HJKMNP-TV-Z]{5}){5}$/)
      const back = await parseSecretKey(s)
      expect(back.accountId).toBe(sk.accountId)
      expect(toHex(back.bytes)).toBe(toHex(sk.bytes))
    }
  })
})

describe('2SKD derivation', () => {
  test.each(keysetV.derivation)('$name', async (v) => {
    const sk = await parseSecretKey(v.secret_key)
    const d = await deriveAukParts(v.password, sk, fromHex(v.salt_hex), v.iterations)
    expect(toHex(d.preparedPassword)).toBe(v.prepared_password_hex)
    expect(toHex(d.pSalt)).toBe(v.p_salt_hex)
    expect(toHex(d.p)).toBe(v.p_hex)
    expect(toHex(d.s)).toBe(v.s_hex)
    expect(toHex(d.auk)).toBe(v.auk_hex)
  })

  test('PBKDF2-SHA256 at 650 000 iterations: measured time', async () => {
    const runs: number[] = []
    for (let i = 0; i < 3; i++) {
      const t = performance.now()
      await pbkdf2(utf8('correct horse battery staple'), new Uint8Array(32), PBKDF2_ITERATIONS, 32)
      runs.push(performance.now() - t)
    }
    console.log(`[crypto] PBKDF2-SHA256 ${PBKDF2_ITERATIONS} iterations (WebCrypto, ${process.version}): ${runs.map((r) => r.toFixed(0)).join(' / ')} ms`)
    expect(Math.min(...runs)).toBeLessThan(5000)
  })
})

const progressOf = (p: Any): KeysetProgress | undefined =>
  p ? { highestActiveKid: p.highest_active_kid, sawEncrypted: p.saw_encrypted, retiredKids: p.retired_kids ?? [] } : undefined

describe('keyset', () => {
  const ksV = keysetV.keysets as Any[]
  const byName = new Map(ksV.map((k) => [k.name, k]))

  test.each(ksV)('unlock: $name', async (v) => {
    const sk = await parseSecretKey(v.secret_key)
    const { vault, rawKeys: raw } = await unlockKeyset(v.keyset, v.password, sk, progressOf(v.progress) ?? NO_PROGRESS)
    expect(vault.activeKid).toBe(v.active_kid)
    expect(Object.fromEntries([...raw].map(([k, b]) => [String(k), toHex(b)]))).toEqual(v.vault_keys)
    expect(vault.kids().filter((k) => vault.isRetired(k))).toEqual(v.retired_kids)
  })

  test('createKeyset with the fixed inputs reproduces the setup vector', async () => {
    const v = ksV.find((k) => k.create)
    const c = v.create
    const { keyset } = await createKeysetWith(v.password, await parseSecretKey(v.secret_key), c.state, {
      salt: fromHex(c.salt_hex),
      vaultKey: fromHex(c.vault_key_hex),
      nonce: fromHex(c.nonce_hex),
      createdAt: c.created_at,
    })
    expect(keyset).toEqual(v.keyset)
  })

  test.each(ksV.filter((k) => k.rotate_from))('rotateVaultKey with the fixed inputs reproduces: $name', async (v) => {
    const { keyset, vault } = await rotateVaultKeyWith(byName.get(v.rotate_from).keyset, v.password, await parseSecretKey(v.secret_key), progressOf(v.progress) ?? NO_PROGRESS, {
      vaultKey: fromHex(v.rotate.vault_key_hex),
      nonce: fromHex(v.rotate.nonce_hex),
      createdAt: v.rotate.created_at,
    })
    expect({ ...keyset, state: v.rotate.state }).toEqual(v.keyset)
    for (const kid of v.retired_kids) expect(vault.isRetired(kid)).toBe(true) // sticky retired kids carried into the vault too
  })

  test('rekeyKeyset with the fixed inputs reproduces the lost-device vector', async () => {
    const v = ksV.find((k) => k.rekey_from)
    const r = v.rekey
    const { keyset, vault } = await rekeyKeysetWith(
      byName.get(v.rekey_from).keyset,
      r.old_password,
      await parseSecretKey(r.old_secret_key),
      v.password,
      await parseSecretKey(v.secret_key),
      NO_PROGRESS,
      { salt: fromHex(r.salt_hex), nonces: r.rewrap_nonces_hex.map(fromHex), vaultKey: fromHex(r.vault_key_hex), nonce: fromHex(r.nonce_hex), createdAt: r.created_at },
    )
    expect({ ...keyset, state: r.state }).toEqual(v.keyset)
    expect(vault.isRetired(1)).toBe(true)
    expect(vault.activeKid).toBe(2)
  })

  test('dropRetiredKeys reproduces the finished lost-device vector, and only with a completion report', async () => {
    const v = ksV.find((k) => k.drop_retired_from)
    const fromV = byName.get(v.drop_retired_from)
    const from = parseKeyset(fromV.keyset)
    const { vault } = await unlockKeyset(from, fromV.password, await parseSecretKey(fromV.secret_key), NO_PROGRESS)
    // only a report issued by verifyRekeyComplete counts; a hand-built one is refused even if it says "complete"
    expect(await code(() => dropRetiredKeys(from, { rekeyKid: from.activeKid, complete: true, problems: [] }, NO_PROGRESS))).toBe('rekey_incomplete')
    const incomplete = await verifyRekeyComplete(vault, beginRekey(from, [{ item: { type: 'note', id: 'pending-note' }, blobs: [] }], { localItemCount: 1, declareEmpty: false }), [])
    expect(incomplete.complete).toBe(false)
    expect(Object.isFrozen(incomplete)).toBe(true)
    expect(await code(() => dropRetiredKeys(from, incomplete, NO_PROGRESS))).toBe('rekey_incomplete')
    // an empty pull is NOT complete unless the vault was declared empty at begin (§5.7.4, fail closed)
    const undeclared = await verifyRekeyComplete(vault, beginRekey(from, [], { localItemCount: 0, declareEmpty: false }), [])
    expect(undeclared.complete).toBe(false)
    expect(await code(() => dropRetiredKeys(from, undeclared, NO_PROGRESS))).toBe('rekey_incomplete')
    const report = await verifyRekeyComplete(vault, beginRekey(from, [], { localItemCount: 0, declareEmpty: true }), [])
    expect(report.complete).toBe(true)
    expect(dropRetiredKeys(from, report, NO_PROGRESS)).toEqual(v.keyset)
  })

  test.each(keysetV.negative as Any[])('negative: $name', async (v) => {
    const sk = await parseSecretKey(v.secret_key)
    expect(await code(unlockKeyset(v.keyset, v.password, sk, progressOf(v.progress) ?? NO_PROGRESS))).toBe(v.error)
  })

  test.each(keysetV.write_refusals as Any[])('refuses to rewrite: $name', async (v) => {
    const sk = await parseSecretKey(v.secret_key)
    const run: Record<string, () => unknown> = {
      rotate: () => rotateVaultKey(v.keyset, v.password, sk, NO_PROGRESS),
      change_secrets: () => changeSecrets(v.keyset, v.password, sk, v.password, sk, NO_PROGRESS),
      rekey: () => rekeyKeyset(v.keyset, v.password, sk, v.password, sk, NO_PROGRESS),
      drop_retired: () => dropRetiredKeys(v.keyset, { rekeyKid: v.keyset.activeKid, complete: true, problems: [] }, NO_PROGRESS),
    }
    expect(await code(run[v.op])).toBe(v.error)
  })

  test.each(keysetV.progress_advance as Any[])('progress: $name', async (v) => {
    const held = new Map<number, Uint8Array>(v.vault_held_kids.map((k: number) => [k, newItemKey()]))
    const vault = await vaultFromRawKeys(v.vault_account_id, Math.max(...v.vault_held_kids), held)
    const ks = parseKeyset(v.keyset)
    const r = advanceProgress(progressOf(v.seen)!, ks, vault, v.keychain_kids)
    expect(r).toEqual(progressOf(v.result))
    expect(kidsToForget(ks, r, vault, v.keychain_kids)).toEqual(v.forget_kids)
  })

  test('progress: advanceProgress only moves forward, and checkKeysetProgress enforces it', async () => {
    const rotatedV = ksV.find((k) => k.rotate_from)
    const setupV = ksV.find((k) => k.create)
    const rotated = parseKeyset(rotatedV.keyset)
    const setup = parseKeyset(setupV.keyset)
    const sk = await parseSecretKey(rotatedV.secret_key)
    const v1 = (await unlockKeyset(setup, setupV.password, sk, NO_PROGRESS)).vault
    const v2 = (await unlockKeyset(rotated, rotatedV.password, sk, NO_PROGRESS)).vault
    let p = advanceProgress(NO_PROGRESS, setup, v1, [])
    expect(p).toEqual({ highestActiveKid: 1, sawEncrypted: false, retiredKids: [] })
    p = advanceProgress(p, rotated, v2, [])
    expect(p).toEqual({ highestActiveKid: 2, sawEncrypted: true, retiredKids: [] })
    expect(await code(() => advanceProgress(p, setup, v2, []))).toBe('keyset_rollback') // an older keyset is never "accepted"
    expect(() => checkKeysetProgress(setup, p)).toThrow(CryptoError)
    expect(() => checkKeysetProgress(rotated, p)).not.toThrow()
  })

  test('round trip with real randomness; JSON survives a server round trip', async () => {
    const sk = generateSecretKey()
    const { keyset, rawKeys: raw } = await createKeyset('hunter2 hunter2', sk, 'migrating')
    const wire = JSON.parse(JSON.stringify(keyset))
    expect(parseKeyset(wire)).toEqual(keyset)
    const back = await unlockKeyset(JSON.stringify(wire), '  hunter2 hunter2 ', sk, NO_PROGRESS) // as text; trimmed
    expect(toHex(back.rawKeys.get(1)!)).toBe(toHex(raw.get(1)!))
    expect(await code(unlockKeyset(wire, 'hunter2 hunter3', sk, NO_PROGRESS))).toBe('unlock_failed')
  })

  test('changeSecrets: new password and Secret Key open the same vault key; the old ones stop working', async () => {
    const sk = generateSecretKey()
    const { keyset, rawKeys: raw } = await createKeyset('old password', sk, 'migrating')
    const sk2 = generateSecretKey(sk.accountId)
    const changed = await changeSecrets(keyset, 'old password', sk, 'new password', sk2, NO_PROGRESS)
    expect(changed.keyset.unlock['2skd'].kdf.salt).not.toBe(keyset.unlock['2skd'].kdf.salt)
    const back = await unlockKeyset(changed.keyset, 'new password', sk2, NO_PROGRESS)
    expect(toHex(back.rawKeys.get(1)!)).toBe(toHex(raw.get(1)!))
    expect(await code(unlockKeyset(changed.keyset, 'old password', sk, NO_PROGRESS))).toBe('unlock_failed')
    expect(await code(unlockKeyset(changed.keyset, 'new password', sk, NO_PROGRESS))).toBe('unlock_failed')
    expect(await code(changeSecrets(keyset, 'old password', sk, 'x', generateSecretKey(), NO_PROGRESS))).toBe('invalid_argument')
  })
})

describe('lost a device (§5.7), end to end with real randomness', () => {
  type Row = Partial<Record<FieldName, string>>
  const N = { type: 'note' as const, id: crypto.randomUUID() }
  const F = { type: 'file' as const, id: crypto.randomUUID() }
  const T = { type: 'note' as const, id: crypto.randomUUID() } // in the trash: soft-deleted, still on the server with content
  const ref: BlobRef = { type: 'file', itemId: F.id, blobId: F.id, kind: 'original' }
  const rk = (k: { type: string; id: string }) => `${k.type}:${k.id}`
  const items: Record<string, ItemRef> = {}
  for (const it of [N, F, T]) items[rk(it)] = it

  async function world() {
    const sk = generateSecretKey()
    const setup = await createKeyset('old password', sk, 'encrypted')
    const ik = newItemKey()
    const fik = newItemKey()
    const tik = newItemKey()
    const server = {
      rows: new Map<string, Row>([
        [rk(N), { title: await sealField(setup.vault, N, 'title', 'secret plans', ik), content: await sealField(setup.vault, N, 'content', 'more secrets', ik) }],
        [rk(F), { meta: await sealField(setup.vault, F, 'meta', encodeFileMeta({ name: 'x.png', mime: 'image/png', ext: 'png' }), fik) }],
        [rk(T), { title: await sealField(setup.vault, T, 'title', 'trashed but restorable', tik), content: await sealField(setup.vault, T, 'content', 'still here', tik) }],
      ]),
      trashed: new Set([rk(T)]),
      extraBlobs: [] as { ref: BlobRef; bytes: Uint8Array }[],
      // every uploaded version is kept until the client says the old one may go (§5.7 step 4)
      blobVersions: [await encryptBlob(setup.vault, fik, ref, utf8('png bytes'))],
    }
    const sk2 = generateSecretKey(sk.accountId)
    const re = await rekeyKeyset(setup.keyset, 'old password', sk, 'new password', sk2, NO_PROGRESS)
    const unlockNew = async () => (await unlockKeyset(re.keyset, 'new password', sk2, NO_PROGRESS)).vault
    const head = (r: BlobRef, bytes: Uint8Array) => ({ ref: r, head: bytes.subarray(0, blobKeyCheckLength(bytes.length)), length: bytes.length })
    // a full pull: trash included, every blob the server lists for the item
    const pull = () =>
      [...server.rows].map(([k, envelopes]) => ({
        item: items[k],
        envelopes,
        blobs: k === rk(F) ? [head(ref, server.blobVersions.at(-1)!), ...server.extraBlobs.map((b) => head(b.ref, b.bytes))] : [],
      }))
    return { sk, sk2, setup, re, ik, fik, server, unlockNew, pull }
  }

  test('crash at every step, a conflicting replay and a stale writer: nothing is lost and step 5 waits for real item keys', async () => {
    const w = await world()
    const { server } = w
    let ledger = beginRekey(w.re.keyset, [
      { item: N, blobs: [] },
      { item: F, blobs: [ref] },
      { item: T, blobs: [] }, // the trash is re-keyed too
    ], { localItemCount: 3, declareEmpty: false })
    expect(() => beginRekey(w.re.keyset, [], { localItemCount: 3, declareEmpty: true })).toThrow(CryptoError) // the device holds items: not empty
    expect(() => beginRekey(w.re.keyset, [{ item: N, blobs: [] }], { localItemCount: 0, declareEmpty: true })).toThrow(CryptoError)
    let saved = JSON.stringify(ledger)
    const restart = async () => {
      const v = await w.unlockNew()
      ledger = restoreLedger(v, saved) // from the persisted JSON text
      return v
    }
    const persist = () => (saved = JSON.stringify(ledger))
    let v = await w.unlockNew()

    // another trusted device edits N before the re-key reaches it: its old item key is refused
    const other = await w.unlockNew()
    const openedOld = await openField(other, N, 'title', server.rows.get(rk(N))!.title!)
    expect(openedOld.mustRekey).toBe(true)
    expect(await code(sealField(other, N, 'title', 'edited too early', openedOld.ik))).toBe('retired_item_key')

    // N: prepare, persist, CRASH before push
    await prepareItem(v, ledger, N, server.rows.get(rk(N))!)
    persist()
    v = await restart()
    expect(ledger.items[rk(N)].state).toBe('sealed')
    expect(await code(sealField(v, N, 'title', 'x', w.ik))).toBe('retired_item_key') // taint survives the restart
    // push lands, CRASH before onFieldsPushed is persisted
    server.rows.set(rk(N), { ...ledger.items[rk(N)].newEnvelopes })
    v = await restart()
    await onFieldsConflict(v, ledger, N, server.rows.get(rk(N))!) // resume: the server already has our new key
    expect(ledger.items[rk(N)].state).toBe('pushed')
    finishItem(ledger, N)
    persist()

    // F: blobs never go before the fields are pushed
    await prepareItem(v, ledger, F, server.rows.get(rk(F))!)
    persist()
    expect(await code(blobStep(v, ledger, F, ref, server.blobVersions.at(-1)!))).toBe('invalid_argument')
    const oldMeta = server.rows.get(rk(F))!.meta!
    server.rows.set(rk(F), { ...ledger.items[rk(F)].newEnvelopes })
    onFieldsPushed(ledger, F)
    persist()
    const newFp = ledger.items[rk(F)].newIkFp
    // the server replays the old meta (our push "lost"): re-apply the SAME new key, never drop it
    server.rows.set(rk(F), { meta: oldMeta })
    await onFieldsConflict(v, ledger, F, server.rows.get(rk(F))!)
    expect(ledger.items[rk(F)].state).toBe('sealed')
    expect(ledger.items[rk(F)].newIkFp).toBe(newFp)
    server.rows.set(rk(F), { ...ledger.items[rk(F)].newEnvelopes })
    onFieldsPushed(ledger, F)
    persist()

    // a reader between fields and blob: new key doesn't open the old blob yet, the old blob is intact
    const newFik = (await openField(v, F, 'meta', server.rows.get(rk(F))!.meta!)).ik
    expect(await code(decryptBlob(newFik, ref, server.blobVersions.at(-1)!))).toBe('decrypt_failed')
    expect(await decryptBlob(w.fik, ref, server.blobVersions.at(-1)!)).toEqual(utf8('png bytes'))

    // blob: upload (old version kept), CRASH before confirm
    const upload = await blobStep(v, ledger, F, ref, server.blobVersions.at(-1)!)
    expect(upload).not.toBeNull()
    server.blobVersions.push(upload!)
    expect(oldBlobDeletable(ledger, F, ref)).toBe(false)
    persist()
    v = await restart()
    expect(await blobStep(v, ledger, F, ref, server.blobVersions.at(-1)!)).toBeNull() // already under the new key
    let report = await verifyRekeyComplete(v, ledger, w.pull())
    expect(report.complete).toBe(false)
    expect(await code(() => dropRetiredKeys(w.re.keyset, report, NO_PROGRESS))).toBe('rekey_incomplete')
    await confirmBlob(v, ledger, F, ref, server.blobVersions.at(-1)!)
    expect(oldBlobDeletable(ledger, F, ref)).toBe(true)
    server.blobVersions.splice(0, server.blobVersions.length - 1) // only now does the old ciphertext go
    expect(ledger.items[rk(F)].state).toBe('done')
    persist()

    // the trashed note is still pending: step 5 won't pass until it is re-keyed as well
    report = await verifyRekeyComplete(v, ledger, w.pull())
    expect(report.problems).toEqual([`${rk(T)}: still under a retired kid`, `${rk(T)}: pending`])
    await prepareItem(v, ledger, T, server.rows.get(rk(T))!)
    server.rows.set(rk(T), { ...ledger.items[rk(T)].newEnvelopes })
    onFieldsPushed(ledger, T)
    finishItem(ledger, T)
    persist()

    // blobs obey the never-again rule too: the re-keying device can't encrypt with F's old key
    expect(await code(encryptBlob(v, w.fik, ref, utf8('new drawing')))).toBe('retired_item_key')
    // a stale writer (a vault that never saw the old key retired) replaces F's blob and adds a page under the old key
    const staleWriter = await w.unlockNew()
    const ref2: BlobRef = { type: 'file', itemId: F.id, blobId: crypto.randomUUID(), kind: 'original' }
    server.blobVersions.push(await encryptBlob(staleWriter, w.fik, ref, utf8('png bytes v2')))
    server.extraBlobs.push({ ref: ref2, bytes: await encryptBlob(staleWriter, w.fik, ref2, utf8('added page')) })
    report = await verifyRekeyComplete(v, ledger, w.pull())
    expect(report.complete).toBe(false)
    expect(report.problems).toHaveLength(2)
    expect(report.problems.every((p) => p.startsWith(`${rk(F)}: blob original/`))).toBe(true)
    // the re-keying device takes both back under F's new key (the old one is a key source)
    trackBlob(ledger, F, ref)
    trackBlob(ledger, F, ref2)
    const up1 = await blobStep(v, ledger, F, ref, server.blobVersions.at(-1)!)
    server.blobVersions.push(up1!)
    await confirmBlob(v, ledger, F, ref, server.blobVersions.at(-1)!)
    const up2 = await blobStep(v, ledger, F, ref2, server.extraBlobs[0].bytes)
    server.extraBlobs[0] = { ref: ref2, bytes: up2! }
    await confirmBlob(v, ledger, F, ref2, up2!)
    server.blobVersions.splice(0, server.blobVersions.length - 1)
    expect(ledger.items[rk(F)].state).toBe('done')
    persist()

    // a stale writer with an item key cached from before the re-key (a vault that never opened kid 1)
    const stale = await w.unlockNew()
    server.rows.set(rk(N), { title: await sealField(stale, N, 'title', 'stale edit', w.ik), content: await sealField(stale, N, 'content', 'more secrets', w.ik) })
    report = await verifyRekeyComplete(v, ledger, w.pull())
    expect(report.problems).toEqual([`${rk(N)}: item key is not the one the re-key wrote`])
    reopenItem(ledger, N)
    await prepareItem(v, ledger, N, server.rows.get(rk(N))!)
    server.rows.set(rk(N), { ...ledger.items[rk(N)].newEnvelopes })
    onFieldsPushed(ledger, N)
    finishItem(ledger, N)

    report = await verifyRekeyComplete(v, ledger, w.pull())
    expect(report).toEqual({ rekeyKid: 2, complete: true, problems: [] })
    const done = dropRetiredKeys(w.re.keyset, report, NO_PROGRESS)
    const after = await unlockKeyset(done, 'new password', w.sk2, advanceProgress(NO_PROGRESS, w.re.keyset, v, []))
    expect((await openField(after.vault, N, 'title', server.rows.get(rk(N))!.title!)).plaintext).toBe('stale edit')
    expect(await decryptBlob((await openField(after.vault, F, 'meta', server.rows.get(rk(F))!.meta!)).ik, ref, server.blobVersions[0])).toEqual(utf8('png bytes v2'))
    expect((await openField(after.vault, T, 'content', server.rows.get(rk(T))!.content!)).plaintext).toBe('still here')
    // the lost device: its cached kid 1 and old item keys open nothing on the server now
    expect(await code(openField(w.setup.vault, N, 'title', server.rows.get(rk(N))!.title!))).toBe('unknown_kid')
    expect(await code(decryptBlob(w.fik, ref, server.blobVersions[0]))).toBe('decrypt_failed')
    // a replayed old envelope after the drop can't even be opened; a replayed pre-re-key keyset is refused
    expect(await code(openField(after.vault, F, 'meta', oldMeta))).toBe('unknown_kid')
    expect(await code(unlockKeyset(w.setup.keyset, 'old password', w.sk, advanceProgress(NO_PROGRESS, done, after.vault, [])))).toBe('keyset_rollback')
  })

  test('only a row gone from the server may be skipped (markGone); trash never is', async () => {
    const w = await world()
    const v = await w.unlockNew()
    const ledger = beginRekey(w.re.keyset, [{ item: T, blobs: [] }], { localItemCount: 1, declareEmpty: false })
    w.server.rows.delete(rk(N))
    w.server.rows.delete(rk(F))
    let report = await verifyRekeyComplete(v, ledger, w.pull())
    expect(report.problems).toEqual([`${rk(T)}: still under a retired kid`, `${rk(T)}: pending`])
    w.server.rows.delete(rk(T)) // purged for good
    report = await verifyRekeyComplete(v, ledger, w.pull())
    expect(report.problems).toEqual([`${rk(T)}: missing from the pull`])
    markGone(ledger, T)
    expect((await verifyRekeyComplete(v, ledger, w.pull())).complete).toBe(true)
  })

  test('re-enrolment after the drop: sticky retired kids, cached old keys forgotten, local edits re-sealed under the new key', async () => {
    const w = await world()
    // a device enrolled before the loss: progress and Keychain hold kid 1
    let progress = advanceProgress(NO_PROGRESS, w.setup.keyset, w.setup.vault, [])
    const localPlaintext = 'offline edit made before the re-key' // D3: the local database is plaintext
    // the re-key runs elsewhere (simplified: re-key N only, drop with a report over N)
    const v = await w.unlockNew()
    const ledger = beginRekey(w.re.keyset, [{ item: N, blobs: [] }], { localItemCount: 1, declareEmpty: false })
    await prepareItem(v, ledger, N, w.server.rows.get(rk(N))!)
    w.server.rows.set(rk(N), { ...ledger.items[rk(N)].newEnvelopes })
    onFieldsPushed(ledger, N)
    finishItem(ledger, N)
    const report = await verifyRekeyComplete(v, ledger, [{ item: N, envelopes: w.server.rows.get(rk(N))! }])
    const done = dropRetiredKeys(w.re.keyset, report, NO_PROGRESS)
    // re-enrolment: new token + new Secret Key + password; the device still has kid 1 cached
    const enrolled = await unlockKeyset(done, 'new password', w.sk2, progress)
    // the password unlock's vault holds only kid 2; the Keychain still has kid 1 from before the loss
    const keychainKids = [...w.setup.rawKeys.keys()]
    expect(enrolled.vault.kids()).toEqual([2])
    expect(advanceProgress(progress, done, enrolled.vault, []).retiredKids).toEqual([]) // without the Keychain kids kid 1 would be missed
    progress = advanceProgress(progress, done, enrolled.vault, keychainKids)
    expect(progress.retiredKids).toEqual([1]) // dropped while held → retired for good
    expect(kidsToForget(done, progress, enrolled.vault, keychainKids)).toEqual([1])
    // a server that later re-lists kid 1 without the flag can't un-retire it
    const relisted = { ...w.re.keyset, vaultKeys: w.re.keyset.vaultKeys.map(({ retired: _r, ...e }) => e) }
    const again = await unlockKeyset(relisted, 'new password', w.sk2, progress)
    expect(again.vault.isRetired(1)).toBe(true)
    expect((await openField(again.vault, F, 'meta', w.server.rows.get(rk(F))!.meta!)).mustRekey).toBe(true)
    // local dirty edits re-sealed with the item's CURRENT key from the server, never a cached one
    const current = await openField(enrolled.vault, N, 'title', w.server.rows.get(rk(N))!.title!)
    expect(current.mustRekey).toBe(false)
    const resealed = await sealField(enrolled.vault, N, 'content', localPlaintext, current.ik)
    expect((await openField(enrolled.vault, N, 'content', resealed)).plaintext).toBe(localPlaintext)
  })

  test('a replayed old envelope before the drop opens but must be re-keyed, never re-sealed with its key', async () => {
    const w = await world()
    const v = await w.unlockNew()
    const old = w.server.rows.get(rk(N))!
    const r = await openField(v, N, 'title', old.title!)
    expect(r).toMatchObject({ plaintext: 'secret plans', kid: 1, mustRekey: true })
    expect(await code(sealField(v, N, 'title', 'edit', r.ik))).toBe('retired_item_key')
    const re = await rekeyItem(v, N, old)
    expect((await openField(v, N, 'title', re.envelopes.title!)).mustRekey).toBe(false)
    expect(await code(sealField(v, N, 'content', 'x', re.oldIk))).toBe('retired_item_key')
  })

  test('rekeyItem refuses fields with different item keys, and a new key equal to the old one', async () => {
    const w = await world()
    const v = await w.unlockNew()
    const mixed = { title: w.server.rows.get(rk(N))!.title!, content: await sealField(w.setup.vault, N, 'content', 'x', newItemKey()) }
    expect(await code(rekeyItem(v, N, mixed))).toBe('item_key_mismatch')
    expect(await code(rekeyItemWith(v, N, w.server.rows.get(rk(N))!, { newIk: w.ik }))).toBe('invalid_argument')
  })
})

describe('field envelopes', () => {
  const vaultP = vaultFromRawKeys(envelopeV.vault.account_id, envelopeV.vault.active_kid, rawKeys(envelopeV.vault.vault_keys))

  test.each(envelopeV.seal)('seal: $name', async (v) => {
    const env = await sealFieldWith(await vaultP, { type: v.type as ItemType, id: v.id }, v.field as FieldName, v.plaintext, fromHex(v.ik_hex), {
      kid: v.kid,
      ikNonce: fromHex(v.ik_nonce_hex),
      nonce: fromHex(v.nonce_hex),
    })
    expect(env).toBe(v.envelope)
  })

  test.each(envelopeV.seal)('open: $name', async (v) => {
    const r = await openField(await vaultP, { type: v.type as ItemType, id: v.id }, v.field as FieldName, v.envelope)
    expect(r.plaintext).toBe(v.plaintext)
    expect(toHex(r.ik)).toBe(v.ik_hex)
    expect(r.kid).toBe(v.kid)
    expect(envelopeKid(v.envelope)).toBe(v.kid)
  })

  test.each(envelopeV.open_errors)('negative: $name', async (v) => {
    expect(await code(openField(await vaultP, { type: v.type as ItemType, id: v.id }, v.field as FieldName, v.envelope))).toBe(v.error)
  })

  test.each(envelopeV.detect)('detect %#', (v) => {
    expect(isEnvelope(v.input)).toBe(v.is_envelope)
  })

  test.each(envelopeV.classify as Any[])('classify %#', async (v) => {
    if (v.error) expect(await code(() => classifyField(v.value, { strict: v.strict }))).toBe(v.error)
    else expect(classifyField(v.value, { strict: v.strict })).toBe(v.result)
  })

  test('readField passes legacy plaintext only while not strict, and never treats rv1: as text', async () => {
    const vault = await vaultP
    const v = envelopeV.seal[0]
    const item = { type: v.type as ItemType, id: v.id }
    expect(await readField(vault, item, 'title', v.envelope, { strict: true })).toEqual({ plaintext: v.plaintext, encrypted: true })
    expect(await readField(vault, item, 'title', 'legacy', { strict: false })).toEqual({ plaintext: 'legacy', encrypted: false })
    expect(await code(readField(vault, item, 'title', 'legacy', { strict: true }))).toBe('plaintext_rejected')
    expect(await code(readField(vault, item, 'title', 'rv1:hello', { strict: false }))).toBe('malformed')
  })

  const rv = envelopeV.rekey_vault
  const rvaultP = vaultFromRawKeys(rv.account_id, rv.active_kid, rawKeys(rv.vault_keys), rv.retired_kids)

  test('lost a device: rekeyItem with the fixed inputs reproduces the vector', async () => {
    const r = envelopeV.rekey as Any
    const nonces = Object.fromEntries(Object.entries(r.nonces as Record<string, Any>).map(([f, n]) => [f, { ikNonce: fromHex(n.ik_nonce_hex), nonce: fromHex(n.nonce_hex) }]))
    const out = await rekeyItemWith(await rvaultP, { type: r.type, id: r.id }, r.input, { newIk: fromHex(r.new_ik_hex), nonces })
    expect(out.envelopes).toEqual(r.output)
    expect(toHex(out.oldIk)).toBe(r.old_ik_hex)
    for (const f of Object.keys(r.output) as FieldName[]) expect(envelopeKid(r.output[f])).toBe(rv.active_kid)
  })

  test('lost a device: a replayed old envelope opens with mustRekey, its key never re-seals, and it is dead after the drop', async () => {
    const r = envelopeV.rekey_replay as Any
    const vault = await vaultFromRawKeys(rv.account_id, rv.active_kid, rawKeys(rv.vault_keys), rv.retired_kids)
    const o = await openField(vault, { type: r.type, id: r.id }, r.field, r.envelope)
    expect(o.plaintext).toBe(r.plaintext)
    expect(o.mustRekey).toBe(r.must_rekey)
    expect(await code(sealField(vault, { type: r.type, id: r.id }, r.field, 'edited', o.ik))).toBe(r.reseal_with_opened_key_error)
    const keep = Object.fromEntries(Object.entries(rv.vault_keys).filter(([k]) => r.after_drop_vault_kids.includes(Number(k))))
    const dropped = await vaultFromRawKeys(rv.account_id, rv.active_kid, rawKeys(keep))
    expect(await code(openField(dropped, { type: r.type, id: r.id }, r.field, r.envelope))).toBe(r.after_drop_error)
  })

  test('sticky retired kids: a kid this device saw retired is mustRekey even when the keyset forgot it', async () => {
    const v = envelopeV.sticky_retired as Any
    const retired = [...new Set([...v.keyset_retired_kids, ...v.progress_retired_kids])]
    const vault = await vaultFromRawKeys(rv.account_id, v.active_kid, rawKeys(v.vault_keys), retired)
    const o = await openField(vault, { type: v.type, id: v.id }, v.field, v.envelope)
    expect(o.mustRekey).toBe(v.must_rekey)
    expect(await code(sealField(vault, { type: v.type, id: v.id }, v.field, 'x', o.ik))).toBe('retired_item_key')
  })

  test.each(envelopeV.rekey_errors as Any[])('rekey error: $name', async (v) => {
    const vault = await vaultFromRawKeys(rv.account_id, rv.active_kid, rawKeys(rv.vault_keys), rv.retired_kids)
    expect(await code(rekeyItemWith(vault, { type: v.type, id: v.id }, v.input, { newIk: fromHex(v.new_ik_hex) }))).toBe(v.error)
  })

  test('lost a device: the ledger reproduces the rekey and conflict vectors', async () => {
    const r = envelopeV.rekey as Any
    const c = envelopeV.rekey_conflict as Any
    const nonces = (n: Record<string, Any>) =>
      Object.fromEntries(Object.entries(n).map(([f, x]) => [f, { ikNonce: fromHex(x.ik_nonce_hex), nonce: fromHex(x.nonce_hex) }]))
    const vault = await vaultFromRawKeys(rv.account_id, rv.active_kid, rawKeys(rv.vault_keys), rv.retired_kids)
    const ks = { activeKid: rv.active_kid, vaultKeys: rv.retired_kids.map((kid: number) => ({ kid, retired: true })) } as Any
    const ledger = beginRekey(ks, [{ item: { type: r.type, id: r.id }, blobs: [] }], { localItemCount: 1, declareEmpty: false })
    const j = await prepareItemWith(vault, ledger, { type: r.type, id: r.id }, r.input, { newIk: fromHex(r.new_ik_hex), nonces: nonces(r.nonces) })
    expect(j.newEnvelopes).toEqual(r.output)
    expect(j.oldIkFps).toEqual([r.old_ik_fingerprint])
    expect(j.newIkFp).toBe(r.new_ik_fingerprint)
    expect(c.job_new_ik_hex).toBe(r.new_ik_hex)
    await onFieldsConflictWith(vault, ledger, { type: c.type, id: c.id }, c.server, { nonces: nonces(c.nonces) })
    expect(j.newEnvelopes!.title).toBe(c.output.title)
    expect(j.newEnvelopes!.content).toBe(r.output.content) // untouched by a conflict on the title alone
    expect(j.state).toBe('sealed')
  })

  test.each(envelopeV.seal_errors as Any[])('seal error: $name', async (v) => {
    expect(await code(sealFieldWith(await rvaultP, { type: v.type, id: v.id }, v.field, v.plaintext, newItemKey(), { kid: v.kid }))).toBe(v.error)
  })

  test('round trips with random keys and nonces; two seals of the same text differ', async () => {
    const vault = await vaultP
    const ik = newItemKey()
    const id = crypto.randomUUID()
    for (const text of ['', 'x', 'ünïcødé 🐦‍⬛', 'a'.repeat(100_000)]) {
      const a = await sealField(vault, { type: 'note', id }, 'content', text, ik)
      const b = await sealField(vault, { type: 'note', id }, 'content', text, ik)
      expect(a).not.toBe(b)
      expect(isEnvelope(a)).toBe(true)
      expect((await openField(vault, { type: 'note', id }, 'content', a)).plaintext).toBe(text)
    }
  })

  test('the item key comes back from any field and opens the item’s blobs', async () => {
    const vault = await vaultP
    const ik = newItemKey()
    const id = crypto.randomUUID()
    const env = await sealField(vault, { type: 'file', id }, 'meta', encodeFileMeta({ name: 'a.png', mime: 'image/png', ext: 'png' }), ik)
    const { ik: back } = await openItemKey(vault, { type: 'file', id }, env)
    expect(toHex(back)).toBe(toHex(ik))
    const ref: BlobRef = { type: 'file', itemId: id, blobId: id, kind: 'original' }
    const blob = await encryptBlob(vault, ik, ref, utf8('png bytes'))
    expect(await decryptBlob(back, ref, blob)).toEqual(utf8('png bytes'))
  })

  test('ids are case-insensitive (Swift prints UUIDs upper case)', async () => {
    const vault = await vaultP
    const v = envelopeV.seal[0]
    const r = await openField(vault, { type: 'note', id: v.id.toUpperCase() }, 'title', v.envelope)
    expect(r.plaintext).toBe(v.plaintext)
  })

  test('rotation: envelopes under the old kid still open; new ones use the active kid', async () => {
    const sk = generateSecretKey()
    const one = await createKeyset('pw pw pw pw', sk, 'migrating')
    const ik = newItemKey()
    const id = crypto.randomUUID()
    const old = await sealField(one.vault, { type: 'note', id }, 'title', 'before', ik)
    const two = await rotateVaultKey(one.keyset, 'pw pw pw pw', sk, NO_PROGRESS)
    expect(two.vault.activeKid).toBe(2)
    expect((await openField(two.vault, { type: 'note', id }, 'title', old)).plaintext).toBe('before')
    const fresh = await sealField(two.vault, { type: 'note', id }, 'title', 'after', ik)
    expect(envelopeKid(old)).toBe(1)
    expect(envelopeKid(fresh)).toBe(2)
    expect(await code(openField(one.vault, { type: 'note', id }, 'title', fresh))).toBe('unknown_kid')
  })

  test('another vault cannot open an envelope', async () => {
    const other = await createKeyset('other', generateSecretKey(), 'migrating')
    const v = envelopeV.seal[0]
    expect(await code(openField(other.vault, { type: 'note', id: v.id }, 'title', v.envelope))).toBe('decrypt_failed')
  })

  test('bad arguments are refused before any crypto', async () => {
    const vault = await vaultP
    const ik = newItemKey()
    expect(await code(sealField(vault, { type: 'note', id: 'x' }, 'meta', '', ik))).toBe('invalid_argument')
    expect(await code(sealField(vault, { type: 'note', id: 'a|b' }, 'title', '', ik))).toBe('invalid_argument')
    expect(await code(sealField(vault, { type: 'note', id: 'x' }, 'title', '', new Uint8Array(16)))).toBe('invalid_argument')
    expect(await code(sealFieldWith(vault, { type: 'note', id: 'x' }, 'title', '', ik, { kid: 9 }))).toBe('unknown_kid')
  })

  test('file meta JSON', () => {
    const m = { name: 'Grüße – plan.pdf', mime: 'application/pdf', ext: 'pdf' }
    expect(encodeFileMeta(m)).toBe(envelopeV.seal.find((s) => s.type === 'file')!.plaintext)
    expect(decodeFileMeta(encodeFileMeta(m))).toEqual(m)
    expect(decodeFileMeta('{"ext":"x","mime":"y","name":"z","extra":1}')).toEqual({ name: 'z', mime: 'y', ext: 'x' })
    expect(() => decodeFileMeta('{"name":1}')).toThrow(CryptoError)
    expect(() => decodeFileMeta('nope')).toThrow(CryptoError)
  })

  test('base64url decoding is strict', () => {
    expect(toBase64Url(fromBase64Url('AAEC_-8'))).toBe('AAEC_-8')
    expect(() => fromBase64Url('AAE')).not.toThrow()
    expect(() => fromBase64Url('AAF')).toThrow(CryptoError) // non-zero dropped bits
    expect(() => fromBase64Url('A')).toThrow(CryptoError)
    expect(() => fromBase64Url('AA==')).toThrow(CryptoError)
  })
})

describe('RVB1 blobs', () => {
  const ik = fromHex(blobV.item_key_hex)
  const blobVaultP = vaultFromRawKeys('B4VEN2', 1, new Map([[1, newItemKey()]]))
  const byName = new Map((blobV.vectors as Any[]).map((v) => [v.name, v]))
  const cache = new Map<string, Uint8Array>()
  async function ciphertextOf(name: string): Promise<Uint8Array> {
    if (!cache.has(name)) {
      const v = byName.get(name)
      cache.set(name, await encryptBlobWith(await blobVaultP, ik, v.ref, plainOf(v.plaintext), { salt: fromHex(v.salt_hex) }))
    }
    return cache.get(name)!
  }

  test.each(blobV.vectors as Any[])('encrypt + decrypt: $name', async (v) => {
    const ct = await ciphertextOf(v.name)
    expect(ct.length).toBe(v.ciphertext_len)
    expect(toHex(await sha256(ct))).toBe(v.ciphertext_sha256)
    if (v.ciphertext_hex !== undefined) expect(toHex(ct)).toBe(v.ciphertext_hex)
    expect(isRvb1(ct)).toBe(true)
    const pt = await decryptBlob(ik, v.ref, ct)
    expect(pt.length).toBe(v.plaintext_len)
    expect(toHex(await sha256(pt))).toBe(toHex(await sha256(plainOf(v.plaintext))))
    const lower = { ...v.ref, itemId: v.ref.itemId.toLowerCase(), blobId: v.ref.blobId.toLowerCase() }
    expect((await decryptBlob(ik, lower, ct)).length).toBe(v.plaintext_len)
  })

  test('lost a device: rekeyBlob with the fixed inputs reproduces the vector', async () => {
    const r = blobV.rekey as Any
    expect(toHex(ik)).toBe(r.old_ik_hex)
    const out = await rekeyBlobWith(await blobVaultP, ik, fromHex(r.new_ik_hex), r.ref, await ciphertextOf(r.base), { salt: fromHex(r.salt_hex) })
    expect(toHex(out)).toBe(r.ciphertext_hex)
    expect(await code(decryptBlob(ik, r.ref, out))).toBe(r.old_key_error)
  })

  test.each(blobV.negative as Any[])('negative: $name', async (v) => {
    let data: Uint8Array
    if (v.ciphertext_hex !== undefined) data = fromHex(v.ciphertext_hex)
    else {
      data = (await ciphertextOf(v.base)).slice()
      const m = v.mutation
      if (m?.op === 'flip_byte') data[m.offset] ^= m.mask
      else if (m?.op === 'truncate') data = data.slice(0, m.length)
      else if (m?.op === 'swap_chunks') {
        const seg = CHUNK_SIZE + 16
        const a = data.slice(36 + m.a * seg, 36 + (m.a + 1) * seg)
        data.set(data.slice(36 + m.b * seg, 36 + (m.b + 1) * seg), 36 + m.a * seg)
        data.set(a, 36 + m.b * seg)
      } else if (m) throw new Error(`unknown mutation ${m.op}`)
    }
    const ref = v.ref ?? byName.get(v.base).ref
    expect(await code(decryptBlob(ik, ref, data))).toBe(v.error)
  })

  test.each(blobV.key_check as Any[])('key check: $name', async (v) => {
    let ct = (await ciphertextOf(v.base)).slice()
    if (v.mutation) ct[v.mutation.offset] ^= v.mutation.mask
    expect(blobKeyCheckLength(v.length)).toBe(v.head_length)
    const run = checkBlobKey(fromHex(v.ik_hex), v.ref, ct.subarray(0, v.head_length), v.length)
    if (v.ok) await run
    else expect(await code(run)).toBe(v.error)
  })

  test.each(blobV.encrypt_errors as Any[])('encrypt error: $name', async (v) => {
    const vault = await vaultFromRawKeys('B4VEN2', 1, new Map([[1, newItemKey()]]))
    for (const fp of v.retired_fingerprints) vault.markRetiredItemKey(fp)
    expect(await code(encryptBlob(vault, fromHex(v.ik_hex), v.ref, utf8('x')))).toBe(v.error)
    expect(await code(rekeyBlob(vault, newItemKey(), fromHex(v.ik_hex), v.ref, new Uint8Array(0)))).not.toBe('no error')
  })

  test('an empty final chunk after a full one is refused (one encoding per plaintext)', async () => {
    const v = byName.get('exactly 1 MiB')
    const ct = await ciphertextOf(v.name)
    const padded = new Uint8Array(ct.length + 16)
    padded.set(ct)
    expect(await code(decryptBlob(ik, v.ref, padded))).toBe('malformed')
  })

  test('random round trips at chunk edges; the same input never encrypts the same twice', async () => {
    const ref: BlobRef = { type: 'hnote', itemId: crypto.randomUUID(), blobId: crypto.randomUUID(), kind: 'background' }
    const key = newItemKey()
    for (const n of [0, 1, CHUNK_SIZE - 1, CHUNK_SIZE, CHUNK_SIZE + 1, 2 * CHUNK_SIZE]) {
      const plain = new Uint8Array(n)
      for (let i = 0; i < n; i += 65536) crypto.getRandomValues(plain.subarray(i, Math.min(n, i + 65536)))
      const a = await encryptBlob(await blobVaultP, key, ref, plain)
      const b = await encryptBlob(await blobVaultP, key, ref, plain)
      expect(toHex(a.subarray(0, 64))).not.toBe(toHex(b.subarray(0, 64)))
      expect(a.length).toBe(36 + n + 16 * Math.max(1, Math.ceil(n / CHUNK_SIZE)))
      expect(toHex(await sha256(await decryptBlob(key, ref, a)))).toBe(toHex(await sha256(plain)))
    }
  })
})

describe('setup QR', () => {
  test.each(setupQrV.format)('format: $name', async (v) => {
    expect(await formatSetupQr({ server: v.server, token: v.token, secretKey: await parseSecretKey(v.secret_key) })).toBe(v.qr)
  })
  test.each(setupQrV.format_errors as Any[])('format error: $name', async (v) => {
    expect(await code(formatSetupQr({ server: v.server, token: v.token, secretKey: await parseSecretKey(v.secret_key) }))).toBe(v.error)
  })
  test.each(setupQrV.parse as Any[])('parse: $name', async (v) => {
    if (v.error) return expect(await code(parseSetupQr(v.input))).toBe(v.error)
    const p = await parseSetupQr(v.input)
    expect(p.server).toBe(v.server)
    expect(p.token).toBe(v.token)
    expect(await formatSecretKey(p.secretKey)).toBe(v.secret_key)
  })
  test('never carries a password: the payload has exactly server, token and sk', async () => {
    const sk: SecretKey = generateSecretKey()
    const qr = await formatSetupQr({ server: 'http://127.0.0.1:1', token: 't', secretKey: sk })
    expect([...new URLSearchParams(qr.split('?')[1]).keys()]).toEqual(['server', 'token', 'sk'])
  })
})

describe('keyset type', () => {
  test('a parsed vector keyset is typed as Keyset', () => {
    const ks: Keyset = parseKeyset((keysetV.keysets as Any[])[0].keyset)
    expect(ks.format).toBe(1)
  })
})
