/**
 * "Lost a device" item and blob steps as a resumable ledger (SPEC.md §5.7).
 *
 * The crypto library owns the state machine; the client owns storage and the
 * network. The ledger is plain JSON holding only ciphertext (envelopes) and
 * item-key fingerprints, never a raw key, so a client can persist it as is.
 * The client MUST persist the ledger durably after every call that changes it,
 * before doing the network step that follows.
 *
 * Per item:   pending ──prepareItem──▶ sealed ──(push ok)──▶ pushed ──blobs confirmed──▶ done   (or gone: no row on the server)
 *                                        ▲  └──(conflict)──▶ onFieldsConflict ┘
 * Per blob:   pending ──blobStep (upload)──▶ uploaded ──confirmBlob──▶ confirmed (old ciphertext may now be deleted)
 */
import { fail } from './errors'
import { checkBlobKey, decryptBlob, encryptBlobWith, type BlobRef } from './blob'
import { canonicalId, itemKeyFingerprint, openField, rekeyItemWith, sealFieldWith, type FieldName, type ItemRef, type RekeyItemFixed } from './envelope'
import { issueCompletion, type RekeyCompletion } from './completion'
import { parseStrictJson } from './json'
import { equalBytes } from './bytes'
import type { Keyset, Vault } from './keyset'
import { retiredKids } from './keyset'

export type BlobJob = { ref: BlobRef; state: 'pending' | 'uploaded' | 'confirmed' }
export type ItemJob = {
  type: ItemRef['type']
  id: string
  /** `gone`: the row no longer exists on the server at all. A trashed (soft-deleted) item is NOT gone: it is re-keyed like any other. */
  state: 'pending' | 'sealed' | 'pushed' | 'done' | 'gone'
  /**
   * Every envelope set that ever carried a key this item's blobs may still be
   * under (the server's fields at each prepare, earlier new fields after a
   * reopen). Ciphertext only; it is how a resumed job finds the old key.
   */
  keySources: Partial<Record<FieldName, string>>[]
  /** The re-sealed fields under the new item key; they ARE the durable copy of that key. */
  newEnvelopes?: Partial<Record<FieldName, string>>
  /** Every item key this item had before (fingerprints): never valid again. */
  oldIkFps: string[]
  newIkFp?: string
  blobs: BlobJob[]
}
export type RekeyLedger = {
  format: 1
  rekeyKid: number
  retiredKids: number[]
  /**
   * §5.7.4: true only when the re-keying device declared the vault empty at
   * `beginRekey`: an empty snapshot, an empty local store, and the owner's
   * explicit confirmation. The ledger never leaves the device, so a server
   * can't set it. An empty pull counts as complete only with it.
   */
  declaredEmpty: boolean
  items: Record<string, ItemJob>
}

const key = (item: ItemRef): string => `${item.type}:${canonicalId(item.id)}`

function job(ledger: RekeyLedger, item: ItemRef): ItemJob {
  const j = ledger.items[key(item)]
  if (!j) fail('invalid_argument', `${key(item)} is not in the re-key ledger`)
  return j
}

/**
 * Start the item phase right after `rekeyKeyset`. `snapshot` is every item on
 * the server at this moment (a full pull, trash included) with its blobs.
 * Items created later are born with fresh item keys and aren't tracked.
 *
 * `localItemCount` is how many items (notes, files, notebooks, trash
 * included) the re-keying device's OWN local store holds; `declareEmpty` is
 * the owner's explicit "this vault is empty". Both are required. A ledger is
 * declared empty only when the snapshot is empty, the local store is empty
 * and the owner confirmed; asking for it otherwise is `invalid_argument`
 * (§5.7.4). A server that withholds items can empty the snapshot but not the
 * device's local store or the owner's answer.
 */
export function beginRekey(
  keyset: Keyset,
  snapshot: { item: ItemRef; blobs: BlobRef[] }[],
  local: { localItemCount: number; declareEmpty: boolean },
): RekeyLedger {
  const retired = retiredKids(keyset)
  if (retired.length === 0) fail('invalid_argument', 'the keyset has no retired kids: run rekeyKeyset first')
  if (!Number.isInteger(local.localItemCount) || local.localItemCount < 0) fail('invalid_argument', 'localItemCount')
  if (local.declareEmpty && (snapshot.length > 0 || local.localItemCount > 0))
    fail('invalid_argument', 'only a vault with no items on the server and none on this device can be declared empty')
  const items: Record<string, ItemJob> = {}
  for (const { item, blobs } of snapshot) {
    items[key(item)] = { type: item.type, id: canonicalId(item.id), state: 'pending', keySources: [], oldIkFps: [], blobs: blobs.map((ref) => ({ ref, state: 'pending' })) }
  }
  return { format: 1, rekeyKid: keyset.activeKid, retiredKids: retired, declaredEmpty: local.declareEmpty === true, items }
}

const isObj = (v: unknown): v is Record<string, unknown> => typeof v === 'object' && v !== null && !Array.isArray(v)
const ITEM_STATES = ['pending', 'sealed', 'pushed', 'done', 'gone']
const BLOB_STATES = ['pending', 'uploaded', 'confirmed']

/**
 * Read a persisted ledger (SPEC.md §5.7.3, normative shape). Text is parsed
 * strictly (§1: a duplicate member → `malformed`); a format other than 1 →
 * `unsupported_version`; any other shape error → `malformed`.
 */
export function parseLedger(input: string | unknown): RekeyLedger {
  const l = typeof input === 'string' ? parseStrictJson(input, 'malformed') : input
  if (!isObj(l)) fail('malformed', 'ledger is not an object')
  if (l.format !== 1) fail(Number.isInteger(l.format) ? 'unsupported_version' : 'malformed', 'ledger format')
  const ints = (v: unknown) => Array.isArray(v) && v.every((x) => Number.isInteger(x))
  const envs = (v: unknown) => isObj(v) && Object.values(v).every((x) => typeof x === 'string')
  if (!Number.isInteger(l.rekeyKid) || !ints(l.retiredKids) || typeof l.declaredEmpty !== 'boolean' || !isObj(l.items)) fail('malformed', 'ledger header')
  if (l.declaredEmpty && Object.keys(l.items).length > 0) fail('malformed', 'a declared-empty ledger has items')
  for (const [k, j] of Object.entries(l.items)) {
    const ok =
      isObj(j) &&
      typeof j.type === 'string' &&
      typeof j.id === 'string' &&
      k === `${j.type}:${j.id}` &&
      ITEM_STATES.includes(j.state as string) &&
      Array.isArray(j.keySources) &&
      j.keySources.every(envs) &&
      (j.newEnvelopes === undefined || envs(j.newEnvelopes)) &&
      Array.isArray(j.oldIkFps) &&
      j.oldIkFps.every((x) => typeof x === 'string') &&
      (j.newIkFp === undefined || typeof j.newIkFp === 'string') &&
      Array.isArray(j.blobs) &&
      j.blobs.every((b) => isObj(b) && isObj(b.ref) && BLOB_STATES.includes(b.state as string))
    if (!ok) fail('malformed', `ledger item ${k}`)
  }
  return l as unknown as RekeyLedger
}

/**
 * After a restart: read the persisted ledger (text or object) and teach a
 * fresh vault every old item key it recorded, so `sealField` and
 * `encryptBlob` keep refusing them. Returns the ledger to continue with.
 */
export function restoreLedger(vault: Vault, persisted: RekeyLedger | string): RekeyLedger {
  const ledger = parseLedger(persisted)
  for (const j of Object.values(ledger.items)) for (const fp of j.oldIkFps) vault.markRetiredItemKey(fp)
  return ledger
}

async function fpOf(vault: Vault, item: ItemRef, envelopes: Partial<Record<FieldName, string>>): Promise<{ fp: string; ik: Uint8Array; kids: number[] }> {
  let first: Uint8Array | null = null
  const kids: number[] = []
  for (const [field, env] of Object.entries(envelopes) as [FieldName, string][]) {
    const r = await openField(vault, item, field, env)
    if (first && !equalBytes(first, r.ik)) fail('item_key_mismatch', `${key(item)}: fields carry different item keys`)
    first ??= r.ik
    kids.push(r.kid)
  }
  if (!first) fail('invalid_argument', 'no fields')
  return { fp: await itemKeyFingerprint(first), ik: first, kids }
}

async function jobNewIk(vault: Vault, item: ItemRef, j: ItemJob): Promise<Uint8Array> {
  const [field, env] = Object.entries(j.newEnvelopes!)[0] as [FieldName, string]
  return (await openField(vault, item, field, env)).ik
}

async function jobOldIks(vault: Vault, item: ItemRef, j: ItemJob): Promise<Uint8Array[]> {
  const out: Uint8Array[] = []
  for (const src of [...j.keySources].reverse()) {
    const [field, env] = Object.entries(src)[0] as [FieldName, string]
    out.push((await openField(vault, item, field, env)).ik)
  }
  return out
}

/**
 * Step 3a: re-seal the item's current server fields under a fresh item key.
 * Every item in the snapshot gets a fresh key whatever kid its fields carry
 * (an item a careless writer re-sealed under the new kid with the old key is
 * caught here too). Persist the ledger and write `newEnvelopes` to the local
 * database BEFORE pushing them.
 */
export async function prepareItem(vault: Vault, ledger: RekeyLedger, item: ItemRef, serverEnvelopes: Partial<Record<FieldName, string>>): Promise<ItemJob> {
  return prepareItemWith(vault, ledger, item, serverEnvelopes, {})
}

/** @internal vectors only (fixed new item key and nonces); not in the package index. */
export async function prepareItemWith(
  vault: Vault,
  ledger: RekeyLedger,
  item: ItemRef,
  serverEnvelopes: Partial<Record<FieldName, string>>,
  opts: RekeyItemFixed,
): Promise<ItemJob> {
  const j = job(ledger, item)
  if (j.state !== 'pending') fail('invalid_argument', `${key(item)} is already ${j.state}`)
  const r = await rekeyItemWith(vault, item, serverEnvelopes, opts)
  const oldFp = await itemKeyFingerprint(r.oldIk)
  Object.assign(j, {
    state: 'sealed',
    keySources: [...j.keySources, { ...serverEnvelopes }],
    newEnvelopes: r.envelopes,
    oldIkFps: j.oldIkFps.includes(oldFp) ? j.oldIkFps : [...j.oldIkFps, oldFp],
    newIkFp: await itemKeyFingerprint(r.newIk),
    blobs: j.blobs.map((b) => ({ ...b, state: 'pending' as const })),
  })
  return j
}

/**
 * `verifyRekeyComplete` flagged a finished item (someone sealed it with a
 * stale item key after it was done): send it back to `pending` so it is
 * re-keyed again from the server's current fields. Its previous keys stay
 * on the never-again list.
 */
export function reopenItem(ledger: RekeyLedger, item: ItemRef): ItemJob {
  const j = job(ledger, item)
  if (j.newIkFp && !j.oldIkFps.includes(j.newIkFp)) j.oldIkFps.push(j.newIkFp)
  if (j.newEnvelopes) j.keySources.push({ ...j.newEnvelopes })
  j.state = 'pending'
  return j
}

/** Step 3b: the server accepted `newEnvelopes`. */
export function onFieldsPushed(ledger: RekeyLedger, item: ItemRef): ItemJob {
  const j = job(ledger, item)
  if (j.state !== 'sealed') fail('invalid_argument', `${key(item)} is ${j.state}, not sealed`)
  j.state = 'pushed'
  return j
}

/**
 * Step 3b, conflict or resume: the server row isn't what we pushed. If it
 * already carries our new item key (our push landed before a crash), the
 * item is `pushed`. Otherwise someone wrote after our snapshot (or the
 * server replayed an old envelope): take the server's text and seal it with
 * the SAME new item key. The new key is never dropped, so blobs that may
 * already sit under it stay readable. Persist, then push `newEnvelopes` again.
 */
export async function onFieldsConflict(vault: Vault, ledger: RekeyLedger, item: ItemRef, serverEnvelopes: Partial<Record<FieldName, string>>): Promise<ItemJob> {
  return onFieldsConflictWith(vault, ledger, item, serverEnvelopes, {})
}

/** @internal vectors only (fixed nonces); not in the package index. */
export async function onFieldsConflictWith(
  vault: Vault,
  ledger: RekeyLedger,
  item: ItemRef,
  serverEnvelopes: Partial<Record<FieldName, string>>,
  opts: { nonces?: Partial<Record<FieldName, { ikNonce: Uint8Array; nonce: Uint8Array }>> },
): Promise<ItemJob> {
  const j = job(ledger, item)
  if (j.state !== 'sealed' && j.state !== 'pushed') fail('invalid_argument', `${key(item)} is ${j.state}`)
  const server = await fpOf(vault, item, serverEnvelopes)
  if (server.fp === j.newIkFp) {
    j.state = 'pushed'
    j.newEnvelopes = { ...serverEnvelopes }
    return j
  }
  const newIk = await jobNewIk(vault, item, j)
  const resealed: Partial<Record<FieldName, string>> = {}
  for (const [field, env] of Object.entries(serverEnvelopes) as [FieldName, string][]) {
    const { plaintext } = await openField(vault, item, field, env)
    resealed[field] = await sealFieldWith(vault, item, field, plaintext, newIk, opts.nonces?.[field] ?? {})
  }
  j.newEnvelopes = { ...j.newEnvelopes, ...resealed } // a field the server row didn't carry keeps our re-keyed value
  j.state = 'sealed'
  return j
}

function blobJob(j: ItemJob, ref: BlobRef): BlobJob {
  const b = j.blobs.find((x) => x.ref.kind === ref.kind && canonicalId(x.ref.blobId) === canonicalId(ref.blobId))
  if (!b) fail('invalid_argument', 'blob not in the ledger')
  return b
}

/**
 * Step 4, only once the item is `pushed` (its new key is durable on the
 * server). `serverBytes` is the blob as the server holds it now. Returns the
 * bytes to upload, or null when the server already has it under the new key
 * (resume after an upload that wasn't confirmed). The upload MUST NOT
 * overwrite the old ciphertext; it is deleted only after `confirmBlob`.
 */
export async function blobStep(vault: Vault, ledger: RekeyLedger, item: ItemRef, ref: BlobRef, serverBytes: Uint8Array): Promise<Uint8Array | null> {
  return blobStepWith(vault, ledger, item, ref, serverBytes, {})
}

/** @internal vectors only (fixed salt); not in the package index. */
export async function blobStepWith(vault: Vault, ledger: RekeyLedger, item: ItemRef, ref: BlobRef, serverBytes: Uint8Array, opts: { salt?: Uint8Array }): Promise<Uint8Array | null> {
  const j = job(ledger, item)
  if (j.state !== 'pushed') fail('invalid_argument', `${key(item)}: push the re-keyed fields before its blobs (state ${j.state})`)
  const b = blobJob(j, ref)
  const newIk = await jobNewIk(vault, item, j)
  try {
    await decryptBlob(newIk, ref, serverBytes)
    b.state = 'uploaded'
    return null
  } catch {
    /* still under the old key */
  }
  for (const oldIk of await jobOldIks(vault, item, j)) {
    let plain: Uint8Array
    try {
      plain = await decryptBlob(oldIk, ref, serverBytes)
    } catch {
      continue
    }
    b.state = 'uploaded'
    return encryptBlobWith(vault, newIk, ref, plain, opts)
  }
  return fail('decrypt_failed', `${key(item)}: the blob opens under none of the item's known keys`)
}

/** Step 4, confirmation: `storedBytes` read back from the server open under the new item key. Then the old ciphertext may go. */
export async function confirmBlob(vault: Vault, ledger: RekeyLedger, item: ItemRef, ref: BlobRef, storedBytes: Uint8Array): Promise<ItemJob> {
  const j = job(ledger, item)
  const b = blobJob(j, ref)
  await decryptBlob(await jobNewIk(vault, item, j), ref, storedBytes)
  b.state = 'confirmed'
  if (j.state === 'pushed' && j.blobs.every((x) => x.state === 'confirmed')) j.state = 'done'
  return j
}

/**
 * A blob the snapshot didn't list (found by `verifyRekeyComplete`, e.g. a page
 * added meanwhile): track it, and send a finished item back to `pushed` so the
 * blob goes through `blobStep` and `confirmBlob` like the others.
 */
export function trackBlob(ledger: RekeyLedger, item: ItemRef, ref: BlobRef): ItemJob {
  const j = job(ledger, item)
  if (!j.blobs.some((x) => x.ref.kind === ref.kind && canonicalId(x.ref.blobId) === canonicalId(ref.blobId))) j.blobs.push({ ref, state: 'pending' })
  else blobJob(j, ref).state = 'pending'
  if (j.state === 'done') j.state = 'pushed'
  return j
}

export const oldBlobDeletable = (ledger: RekeyLedger, item: ItemRef, ref: BlobRef): boolean => blobJob(job(ledger, item), ref).state === 'confirmed'

/** An item with no blobs is done as soon as its fields are pushed. */
export function finishItem(ledger: RekeyLedger, item: ItemRef): ItemJob {
  const j = job(ledger, item)
  if (j.state === 'pushed' && j.blobs.every((x) => x.state === 'confirmed')) j.state = 'done'
  return j
}

/**
 * The row no longer exists on the server at all (hard-deleted / purged). A
 * trashed item still exists, with its content, and can be restored: it is
 * re-keyed like any other and must never be marked gone.
 */
export function markGone(ledger: RekeyLedger, item: ItemRef): ItemJob {
  const j = job(ledger, item)
  j.state = 'gone'
  return j
}

/** One blob as the server lists it: its first `blobKeyCheckLength(length)` bytes and its total length. */
export type ServerBlob = { ref: BlobRef; head: Uint8Array; length: number }

/**
 * Step 5's check (SPEC.md §5.7.4) over a FULL fresh pull, trash included. It is
 * about item keys, not kids. Every ledger item must be done (or gone) and its
 * fields must open, under a non-retired kid, to exactly the item key the
 * ledger recorded as new; every blob the server lists for it, including ones
 * the snapshot never saw, must open under that key. Items the snapshot didn't
 * have must not use a retired kid or an old item key, and their blobs must
 * open under their own key. The result feeds `dropRetiredKeys` on this device.
 */
export async function verifyRekeyComplete(
  vault: Vault,
  ledger: RekeyLedger,
  serverItems: { item: ItemRef; envelopes: Partial<Record<FieldName, string>>; blobs?: ServerBlob[] }[],
): Promise<RekeyCompletion> {
  const problems: string[] = []
  const oldFps = new Set(Object.values(ledger.items).flatMap((j) => j.oldIkFps))
  const seen = new Set<string>()
  for (const { item, envelopes, blobs = [] } of serverItems) {
    const k = key(item)
    seen.add(k)
    const j = ledger.items[k]
    let info: { fp: string; ik: Uint8Array; kids: number[] }
    try {
      info = await fpOf(vault, item, envelopes)
    } catch (e) {
      problems.push(`${k}: ${(e as Error).message}`)
      continue
    }
    if (info.kids.some((kid) => ledger.retiredKids.includes(kid) || vault.isRetired(kid))) problems.push(`${k}: still under a retired kid`)
    if (j) {
      if (j.state !== 'done') problems.push(`${k}: ${j.state}`)
      else if (info.fp !== j.newIkFp) problems.push(`${k}: item key is not the one the re-key wrote`)
    } else if (oldFps.has(info.fp)) problems.push(`${k}: uses an old item key`)
    for (const b of blobs) {
      try {
        await checkBlobKey(info.ik, b.ref, b.head, b.length)
      } catch (e) {
        problems.push(`${k}: blob ${b.ref.kind}/${canonicalId(b.ref.blobId)} does not open under the item's key (${(e as Error).message})`)
      }
    }
  }
  for (const [k, j] of Object.entries(ledger.items)) if (!seen.has(k) && j.state !== 'gone') problems.push(`${k}: missing from the pull`)
  // §5.7.4 fail closed: an empty snapshot proves nothing (a server can withhold everything) unless the
  // device declared the vault empty at begin; and a declared-empty vault must still pull empty.
  if (Object.keys(ledger.items).length === 0 && !ledger.declaredEmpty) problems.push('empty snapshot: the vault was not declared empty at beginRekey')
  if (ledger.declaredEmpty && serverItems.length > 0) problems.push(`declared empty, but the pull has ${serverItems.length} item(s): start the re-key again with a real snapshot`)
  return issueCompletion(ledger.rekeyKid, problems)
}
