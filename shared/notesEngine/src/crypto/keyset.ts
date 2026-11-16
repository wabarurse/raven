/**
 * The keyset (SPEC.md §5): the only key material the server stores. Format 1
 * keeps each unlock method's parameters under `unlock.<method>` and each vault
 * key's wrapped copies under `wrapped.<method>`. Version 1 defines one method,
 * `2skd` (password + Secret Key). A later recovery code (owner decision D10)
 * would add `unlock.recovery` and `wrapped.recovery` beside it: readers ignore
 * methods they don't know, and writers that don't know a method refuse to
 * rewrite the keyset (§5.5), so the addition can never be silently dropped.
 */
import { CryptoError, fail } from './errors'
import { fromBase64, toBase64, utf8 } from './bytes'
import { aesKey, KEY_LEN, NONCE_LEN, open, seal, TAG_LEN } from './primitives'
import { randomBytes } from './provider'
import { deriveAuk, KDF_ALG, KDF_SALT_LEN, PBKDF2_ITERATIONS, PBKDF2_MAX_ITERATIONS, PBKDF2_MIN_ITERATIONS } from './kdf'
import { isAccountId, type SecretKey } from './secretKey'
import { isIssuedCompletion, type RekeyCompletion } from './completion'
import { parseStrictJson } from './json'

export const KEYSET_FORMAT = 1
export const METHOD_2SKD = '2skd'
export const MAX_KID = 0xffff
const WRAPPED_LEN = NONCE_LEN + KEY_LEN + TAG_LEN // 60

export type KeysetState = 'plaintext' | 'migrating' | 'encrypted'
const STATES: readonly KeysetState[] = ['plaintext', 'migrating', 'encrypted']

export type Pbkdf2Params = { alg: 'pbkdf2-sha256'; iterations: number; salt: string }
export type VaultKeyEntry = {
  kid: number
  createdAt: string
  /** Set by "lost a device" (§5.7): still opens old envelopes, never seals new ones. */
  retired?: boolean
  /** method → base64(nonce‖ct‖tag) of the 32-byte vault key. */
  wrapped: { [METHOD_2SKD]: string } & Record<string, string>
}
export type Keyset = {
  format: 1
  accountId: string
  /** method → parameters. Unknown methods are ignored on read; writers refuse them (§5.5). */
  unlock: { [METHOD_2SKD]: { kdf: Pbkdf2Params } } & Record<string, unknown>
  vaultKeys: VaultKeyEntry[]
  activeKid: number
  /** Server-read fields (plan §3.3). Clients also use `state` for §5.8 and §6.4. */
  state: KeysetState
  minClient: number
  revision: number
}

/** AAD of a vault-key wrap: `raven keyset v1|<method>|<accountId>|<kid>`. */
export const keysetAad = (method: string, accountId: string, kid: number): Uint8Array =>
  utf8(`raven keyset v1|${method}|${accountId}|${kid}`)

/** Unlocked vault keys as non-extractable WebCrypto keys, by kid. */
export class Vault {
  readonly accountId: string
  readonly activeKid: number
  readonly #keys: Map<number, CryptoKey>
  readonly #retired: Set<number>
  readonly #retiredItemKeys = new Set<string>()
  constructor(accountId: string, activeKid: number, keys: Map<number, CryptoKey>, retired: Iterable<number> = []) {
    if (!keys.has(activeKid)) fail('invalid_argument', 'active kid missing')
    this.accountId = accountId
    this.activeKid = activeKid
    this.#keys = keys
    this.#retired = new Set(retired)
    if (this.#retired.has(activeKid)) fail('invalid_argument', 'the active kid cannot be retired')
  }
  kids(): number[] {
    return [...this.#keys.keys()].sort((a, b) => a - b)
  }
  isRetired(kid: number): boolean {
    return this.#retired.has(kid)
  }
  /** §5.7: an item key (by `itemKeyFingerprint`) that must never seal again. Persist these from the re-key ledger. */
  markRetiredItemKey(fingerprint: string): void {
    this.#retiredItemKeys.add(fingerprint)
  }
  isRetiredItemKey(fingerprint: string): boolean {
    return this.#retiredItemKeys.has(fingerprint)
  }
  key(kid: number): CryptoKey {
    const k = this.#keys.get(kid)
    if (!k) fail('unknown_kid', `kid ${kid}`)
    return k
  }
}

/** Rebuild a Vault from raw vault keys (e.g. read back from the Keychain, plan D4). */
export async function vaultFromRawKeys(
  accountId: string,
  activeKid: number,
  raw: Map<number, Uint8Array>,
  retired: Iterable<number> = [],
): Promise<Vault> {
  const keys = new Map<number, CryptoKey>()
  for (const [kid, bytes] of raw) {
    if (!validKid(kid)) fail('invalid_argument', 'kid')
    keys.set(kid, await aesKey(bytes, false))
  }
  return new Vault(accountId, activeKid, keys, retired)
}

const validKid = (k: unknown): k is number => Number.isInteger(k) && (k as number) >= 1 && (k as number) <= MAX_KID
const isObj = (v: unknown): v is Record<string, unknown> => typeof v === 'object' && v !== null && !Array.isArray(v)

function b64Len(v: unknown, len: number, what: string): Uint8Array {
  if (typeof v !== 'string') fail('bad_keyset', what)
  let b: Uint8Array
  try {
    b = fromBase64(v)
  } catch {
    return fail('bad_keyset', `${what}: base64`)
  }
  if (b.length !== len) fail('bad_keyset', `${what}: length`)
  return b
}

/** Validate keyset JSON (already parsed). Checks run in the order SPEC.md §5.3 lists. */
export function parseKeyset(input: unknown): Keyset {
  // Keysets travel as JSON text; parse it strictly (§1: duplicate members → bad_keyset).
  const json = typeof input === 'string' ? parseStrictJson(input, 'bad_keyset') : input
  if (!isObj(json)) fail('bad_keyset', 'not an object')
  if (!Number.isInteger(json.format)) fail('bad_keyset', 'format')
  if (json.format !== KEYSET_FORMAT) fail('unsupported_version', `keyset format ${json.format}`)
  if (typeof json.accountId !== 'string' || !isAccountId(json.accountId)) fail('bad_keyset', 'accountId')
  const unlock = json.unlock
  if (!isObj(unlock) || !isObj(unlock[METHOD_2SKD]) || !isObj(unlock[METHOD_2SKD].kdf)) fail('bad_keyset', 'unlock.2skd.kdf')
  const kdf = unlock[METHOD_2SKD].kdf as Record<string, unknown>
  if (typeof kdf.alg !== 'string') fail('bad_keyset', 'kdf.alg')
  if (kdf.alg !== KDF_ALG) fail('unsupported_kdf', kdf.alg)
  const it = kdf.iterations
  if (!Number.isInteger(it) || (it as number) < PBKDF2_MIN_ITERATIONS || (it as number) > PBKDF2_MAX_ITERATIONS)
    fail('bad_keyset', 'kdf.iterations out of range')
  b64Len(kdf.salt, KDF_SALT_LEN, 'kdf.salt')
  if (!Array.isArray(json.vaultKeys) || json.vaultKeys.length === 0) fail('bad_keyset', 'vaultKeys')
  const seen = new Set<number>()
  const retired = new Set<number>()
  for (const e of json.vaultKeys) {
    if (!isObj(e) || !validKid(e.kid) || seen.has(e.kid)) fail('bad_keyset', 'vaultKeys[].kid')
    seen.add(e.kid)
    if (typeof e.createdAt !== 'string') fail('bad_keyset', 'vaultKeys[].createdAt')
    if (e.retired !== undefined && typeof e.retired !== 'boolean') fail('bad_keyset', 'vaultKeys[].retired')
    if (e.retired === true) retired.add(e.kid)
    if (!isObj(e.wrapped)) fail('bad_keyset', 'vaultKeys[].wrapped')
    b64Len(e.wrapped[METHOD_2SKD], WRAPPED_LEN, 'vaultKeys[].wrapped.2skd')
  }
  if (!validKid(json.activeKid) || !seen.has(json.activeKid) || retired.has(json.activeKid)) fail('bad_keyset', 'activeKid')
  if (!STATES.includes(json.state as KeysetState)) fail('bad_keyset', 'state')
  if (!Number.isInteger(json.minClient) || (json.minClient as number) < 1) fail('bad_keyset', 'minClient')
  if (!Number.isInteger(json.revision) || (json.revision as number) < 0) fail('bad_keyset', 'revision')
  return json as unknown as Keyset
}

export const retiredKids = (ks: Keyset): number[] => ks.vaultKeys.filter((e) => e.retired === true).map((e) => e.kid)

// --- §5.8 rollback protection ---------------------------------------------------

/**
 * What a device persists about the keysets it has accepted (SPEC.md §5.8).
 * `retiredKids` is sticky: a kid once seen retired (or dropped while this
 * device held its key) stays retired whatever a later, unauthenticated
 * keyset says.
 */
export type KeysetProgress = { highestActiveKid: number; sawEncrypted: boolean; retiredKids: number[] }
export const NO_PROGRESS: KeysetProgress = { highestActiveKid: 0, sawEncrypted: false, retiredKids: [] }

const union = (...xs: Iterable<number>[]): number[] => [...new Set(xs.flatMap((x) => [...x]))].sort((a, b) => a - b)

/** The kids a device treats as retired: the keyset's flags plus every kid it has ever seen retired. */
export const effectiveRetiredKids = (ks: Keyset, seen: KeysetProgress): number[] => union(retiredKids(ks), seen.retiredKids)

/**
 * §5.8: vault keys a device must delete from the Keychain after accepting
 * `ks` (pass the progress AFTER `advanceProgress`): every held kid that is
 * retired (by flag or sticky record) or that the keyset no longer lists
 * (dropped). "Held" = the vault's kids ∪ `keychainKids` (every kid the
 * device has stored, which a password unlock's vault doesn't show).
 * Nothing for a keyset `vault` can't verify, so a forged keyset can't wipe
 * the Keychain. Only the re-keying device keeps retired keys, in memory, for
 * the length of the re-key.
 */
export function kidsToForget(ks: Keyset, seen: KeysetProgress, vault: Vault, keychainKids: Iterable<number>): number[] {
  if (vault.accountId !== ks.accountId || !vault.kids().includes(ks.activeKid)) return []
  const listed = new Set(ks.vaultKeys.map((e) => e.kid))
  const retired = new Set(effectiveRetiredKids(ks, seen))
  return union(vault.kids(), keychainKids).filter((k) => retired.has(k) || !listed.has(k))
}

/**
 * Refuse a keyset older than one this device already accepted: a lower
 * `activeKid` (a server undoing a rotation or a "lost a device" re-key) or a
 * state other than `encrypted` after `encrypted` was seen (a server re-opening
 * the plaintext path, §6.4). The owner's explicit "decrypt my notes" clears
 * `sawEncrypted` on purpose; nothing else does.
 */
export function checkKeysetProgress(ks: Keyset, seen: KeysetProgress): void {
  if (ks.activeKid < seen.highestActiveKid) fail('keyset_rollback', `activeKid ${ks.activeKid} < ${seen.highestActiveKid}`)
  if (seen.sawEncrypted && ks.state !== 'encrypted') fail('keyset_rollback', `state ${ks.state} after encrypted`)
  if ((seen.retiredKids ?? []).includes(ks.activeKid)) fail('keyset_rollback', `activeKid ${ks.activeKid} was retired`)
}

/**
 * The progress to persist after accepting `ks` (§5.8). It only advances when
 * `vault` (a verified unlock, or keys from the Keychain) is this account's and
 * holds the vault key for `ks.activeKid`. A keyset this device couldn't verify,
 * such as a forged `activeKid: 65535` with a junk wrap, changes nothing, so it
 * can't lock the device out of the genuine keyset later. Pass `keychainKids`
 * (every kid the device has stored) so a key held only in the Keychain, and
 * dropped by `ks`, still becomes a sticky retired kid, e.g. on re-enrolment
 * by password, whose vault holds only the keyset's kids.
 */
export function advanceProgress(seen: KeysetProgress, ks: Keyset, vault: Vault, keychainKids: Iterable<number>): KeysetProgress {
  if (vault.accountId !== ks.accountId || !vault.kids().includes(ks.activeKid)) return seen
  checkKeysetProgress(ks, seen) // only a keyset that passes §5.8 is accepted at all
  const listed = new Set(ks.vaultKeys.map((e) => e.kid))
  return {
    highestActiveKid: Math.max(seen.highestActiveKid, ks.activeKid),
    sawEncrypted: seen.sawEncrypted || ks.state === 'encrypted',
    retiredKids: union(seen.retiredKids ?? [], retiredKids(ks), union(vault.kids(), keychainKids).filter((k) => !listed.has(k))),
  }
}

// --- unlock ----------------------------------------------------------------------

export type UnlockResult = {
  vault: Vault
  /** Raw vault keys for the Keychain (D4). Callers should `fill(0)` them once stored. */
  rawKeys: Map<number, Uint8Array>
}

async function unwrapAll(ks: Keyset, auk: Uint8Array, retired?: number[]): Promise<UnlockResult> {
  const aukKey = await aesKey(auk)
  const rawKeys = new Map<number, Uint8Array>()
  const keys = new Map<number, CryptoKey>()
  for (const e of ks.vaultKeys) {
    let vk: Uint8Array
    try {
      vk = await open(aukKey, fromBase64(e.wrapped[METHOD_2SKD]), keysetAad(METHOD_2SKD, ks.accountId, e.kid))
    } catch (err) {
      if (err instanceof CryptoError && err.code === 'decrypt_failed') fail('unlock_failed', 'password or Secret Key is wrong')
      throw err
    }
    if (vk.length !== KEY_LEN) fail('bad_keyset', 'vault key length')
    rawKeys.set(e.kid, vk)
    keys.set(e.kid, await aesKey(vk, false))
  }
  return { vault: new Vault(ks.accountId, ks.activeKid, keys, retired ?? retiredKids(ks)), rawKeys }
}

/**
 * Password + Secret Key → vault (SPEC.md §5.4). `unlock_failed` when either
 * secret is wrong (they're indistinguishable). `progress` is the device's
 * persisted §5.8 state and is required: pass `NO_PROGRESS` only on a device
 * that has never accepted a keyset. A rolled-back keyset is refused.
 */
export async function unlockKeyset(json: unknown, password: string, sk: SecretKey, progress: KeysetProgress): Promise<UnlockResult> {
  const ks = parseKeyset(json)
  checkKeysetProgress(ks, progress)
  if (sk.accountId !== ks.accountId) fail('wrong_account', 'this Secret Key belongs to another account')
  const kdf = ks.unlock[METHOD_2SKD].kdf
  const auk = await deriveAuk(password, sk, fromBase64(kdf.salt), kdf.iterations)
  try {
    return await unwrapAll(ks, auk, effectiveRetiredKids(ks, progress))
  } finally {
    auk.fill(0)
  }
}

// --- writers -----------------------------------------------------------------------
//
// Each writer has a public form (all randomness from the CSPRNG) and a
// `…With` form that also takes fixed nonces / salts / keys. The `…With` forms
// exist for the test vectors only: they are exported from this module for the
// tests and NOT from the package index (crypto/index.ts). Passing a fixed
// nonce in an app would reuse it.

/** §5.5: a writer refuses a keyset that carries an unlock method (or wrap) it doesn't implement. */
export function assertWritable(ks: Keyset): void {
  for (const m of Object.keys(ks.unlock)) if (m !== METHOD_2SKD) fail('unknown_unlock_method', m)
  for (const e of ks.vaultKeys) for (const m of Object.keys(e.wrapped)) if (m !== METHOD_2SKD) fail('unknown_unlock_method', m)
}

/** Vectors only (see above). */
export type CreateFixed = {
  createdAt?: string
  salt?: Uint8Array
  vaultKey?: Uint8Array
  nonce?: Uint8Array
  iterations?: number
}

async function wrap(auk: CryptoKey, accountId: string, kid: number, vk: Uint8Array, nonce: Uint8Array): Promise<string> {
  return toBase64(await seal(auk, nonce, vk, keysetAad(METHOD_2SKD, accountId, kid)))
}

const kdfParams = (iterations: number, salt: Uint8Array): { kdf: Pbkdf2Params } => ({ kdf: { alg: KDF_ALG, iterations, salt: toBase64(salt) } })

/** First-device setup: new kdf salt, new vault key `kid 1`. */
export async function createKeyset(password: string, sk: SecretKey, state: KeysetState = 'migrating'): Promise<{ keyset: Keyset } & UnlockResult> {
  return createKeysetWith(password, sk, state, {})
}

/** @internal vectors only; not in the package index. */
export async function createKeysetWith(password: string, sk: SecretKey, state: KeysetState, fixed: CreateFixed): Promise<{ keyset: Keyset } & UnlockResult> {
  const salt = fixed.salt ?? randomBytes(KDF_SALT_LEN)
  const iterations = fixed.iterations ?? PBKDF2_ITERATIONS
  const vk = fixed.vaultKey ?? randomBytes(KEY_LEN)
  if (vk.length !== KEY_LEN) fail('invalid_argument', 'vault key length')
  const auk = await deriveAuk(password, sk, salt, iterations)
  const aukKey = await aesKey(auk)
  auk.fill(0)
  const keyset: Keyset = {
    format: KEYSET_FORMAT,
    accountId: sk.accountId,
    unlock: { [METHOD_2SKD]: kdfParams(iterations, salt) },
    vaultKeys: [
      {
        kid: 1,
        createdAt: fixed.createdAt ?? new Date().toISOString(),
        wrapped: { [METHOD_2SKD]: await wrap(aukKey, sk.accountId, 1, vk, fixed.nonce ?? randomBytes(NONCE_LEN)) },
      },
    ],
    activeKid: 1,
    state,
    minClient: 1,
    revision: 0,
  }
  const vault = await vaultFromRawKeys(sk.accountId, 1, new Map([[1, vk]]))
  return { keyset, vault, rawKeys: new Map([[1, vk]]) }
}

/** Vectors only. */
export type RewrapFixed = { salt?: Uint8Array; nonces?: Uint8Array[] }
/** Vectors only. */
export type AddKeyFixed = { vaultKey?: Uint8Array; nonce?: Uint8Array; createdAt?: string }
/** Vectors only. */
export type RekeyFixed = RewrapFixed & AddKeyFixed

/**
 * Re-wrap every vault key of `ks` under a new AUK (fresh salt). Entries in
 * `retired` (the keyset's flags ∪ the device's sticky set, §5.8) and, for a
 * re-key, every entry come out with `retired: true`.
 */
async function rewrapAll(ks: Keyset, unlocked: UnlockResult, newPassword: string, newSk: SecretKey, fixed: RewrapFixed, retireAll: boolean, retired: Set<number>) {
  if (newSk.accountId !== ks.accountId) fail('invalid_argument', 'a new Secret Key keeps the account id')
  const salt = fixed.salt ?? randomBytes(KDF_SALT_LEN)
  const iterations = Math.max(PBKDF2_ITERATIONS, ks.unlock[METHOD_2SKD].kdf.iterations)
  const auk = await deriveAuk(newPassword, newSk, salt, iterations)
  const aukKey = await aesKey(auk)
  auk.fill(0)
  const vaultKeys: VaultKeyEntry[] = []
  for (const [i, e] of ks.vaultKeys.entries()) {
    const vk = unlocked.rawKeys.get(e.kid)!
    const entry: VaultKeyEntry = {
      kid: e.kid,
      createdAt: e.createdAt,
      wrapped: { [METHOD_2SKD]: await wrap(aukKey, ks.accountId, e.kid, vk, fixed.nonces?.[i] ?? randomBytes(NONCE_LEN)) },
    }
    if (retireAll || retired.has(e.kid)) entry.retired = true
    vaultKeys.push(entry)
  }
  return { aukKey, vaultKeys, unlock: { [METHOD_2SKD]: kdfParams(iterations, salt) } }
}

/** §5.8: an entry the device knows is retired but the keyset doesn't flag gets the flag back. */
const carryRetired = (entries: VaultKeyEntry[], retired: Set<number>): VaultKeyEntry[] =>
  entries.map((e) => (retired.has(e.kid) && e.retired !== true ? { ...e, retired: true } : e))

/**
 * Re-wrap every vault key under a new password and/or Secret Key with a fresh
 * kdf salt (plan §2.7 "password change"). No item data changes. The Secret Key
 * must keep the account id. Refuses keysets with unknown unlock methods (§5.5).
 */
export async function changeSecrets(
  json: unknown,
  password: string,
  sk: SecretKey,
  newPassword: string,
  newSk: SecretKey,
  progress: KeysetProgress,
): Promise<{ keyset: Keyset } & UnlockResult> {
  return changeSecretsWith(json, password, sk, newPassword, newSk, progress, {})
}

/** @internal vectors only; not in the package index. */
export async function changeSecretsWith(
  json: unknown,
  password: string,
  sk: SecretKey,
  newPassword: string,
  newSk: SecretKey,
  progress: KeysetProgress,
  fixed: RewrapFixed,
): Promise<{ keyset: Keyset } & UnlockResult> {
  const ks = parseKeyset(json)
  assertWritable(ks)
  const unlocked = await unlockKeyset(ks, password, sk, progress)
  const retired = new Set(effectiveRetiredKids(ks, progress))
  const { vaultKeys, unlock } = await rewrapAll(ks, unlocked, newPassword, newSk, fixed, false, retired)
  return { keyset: { ...ks, unlock, vaultKeys }, ...unlocked }
}

/** §5.5: kids only grow. 65535 used (any key, retired or not) → `kid_exhausted`; no wrap-around. */
function nextKid(vaultKeys: VaultKeyEntry[]): number {
  const kid = Math.max(...vaultKeys.map((e) => e.kid)) + 1
  if (kid > MAX_KID) fail('kid_exhausted', 'kid 65535 is used: no rotation or re-key is possible on this keyset')
  return kid
}

async function addVaultKey(
  ks: Keyset,
  vaultKeys: VaultKeyEntry[],
  unlock: Keyset['unlock'],
  unlocked: UnlockResult,
  aukKey: CryptoKey,
  fixed: AddKeyFixed,
  retired: Set<number>,
): Promise<{ keyset: Keyset } & UnlockResult> {
  const kid = nextKid(vaultKeys)
  const vk = fixed.vaultKey ?? randomBytes(KEY_LEN)
  if (vk.length !== KEY_LEN) fail('invalid_argument', 'vault key length')
  const entry: VaultKeyEntry = {
    kid,
    createdAt: fixed.createdAt ?? new Date().toISOString(),
    wrapped: { [METHOD_2SKD]: await wrap(aukKey, ks.accountId, kid, vk, fixed.nonce ?? randomBytes(NONCE_LEN)) },
  }
  const keyset: Keyset = { ...ks, unlock, vaultKeys: [...carryRetired(vaultKeys, retired), entry], activeKid: kid }
  const rawKeys = new Map(unlocked.rawKeys).set(kid, vk)
  return { keyset, rawKeys, vault: await vaultFromRawKeys(ks.accountId, kid, rawKeys, union(retiredKids(keyset), retired)) }
}

/**
 * Routine rotation (SPEC.md §5.5): add vault key `max(kid)+1` and make it
 * active. Items move over by re-wrapping their existing item keys. This does
 * NOT revoke a device that already holds an old vault key; that is the
 * lost-device re-key (§5.7). Sticky retired kids (§5.8) stay retired.
 */
export async function rotateVaultKey(json: unknown, password: string, sk: SecretKey, progress: KeysetProgress): Promise<{ keyset: Keyset } & UnlockResult> {
  return rotateVaultKeyWith(json, password, sk, progress, {})
}

/** @internal vectors only; not in the package index. */
export async function rotateVaultKeyWith(
  json: unknown,
  password: string,
  sk: SecretKey,
  progress: KeysetProgress,
  fixed: AddKeyFixed,
): Promise<{ keyset: Keyset } & UnlockResult> {
  const ks = parseKeyset(json)
  assertWritable(ks)
  nextKid(ks.vaultKeys)
  checkKeysetProgress(ks, progress)
  if (sk.accountId !== ks.accountId) fail('wrong_account')
  const kdf = ks.unlock[METHOD_2SKD].kdf
  const auk = await deriveAuk(password, sk, fromBase64(kdf.salt), kdf.iterations)
  try {
    const retired = new Set(effectiveRetiredKids(ks, progress))
    const unlocked = await unwrapAll(ks, auk, [...retired])
    return await addVaultKey(ks, ks.vaultKeys, ks.unlock, unlocked, await aesKey(auk), fixed, retired)
  } finally {
    auk.fill(0)
  }
}

/**
 * "Lost a device", keyset step (SPEC.md §5.7): a new Secret Key (same account
 * id) and password, a fresh kdf salt, every existing vault key re-wrapped and
 * marked `retired`, and a new active vault key. Retired keys still open old
 * envelopes while items are re-keyed through the ledger in rekey.ts; then
 * `dropRetiredKeys` removes them.
 */
export async function rekeyKeyset(
  json: unknown,
  password: string,
  sk: SecretKey,
  newPassword: string,
  newSk: SecretKey,
  progress: KeysetProgress,
): Promise<{ keyset: Keyset } & UnlockResult> {
  return rekeyKeysetWith(json, password, sk, newPassword, newSk, progress, {})
}

/** @internal vectors only; not in the package index. */
export async function rekeyKeysetWith(
  json: unknown,
  password: string,
  sk: SecretKey,
  newPassword: string,
  newSk: SecretKey,
  progress: KeysetProgress,
  fixed: RekeyFixed,
): Promise<{ keyset: Keyset } & UnlockResult> {
  const ks = parseKeyset(json)
  assertWritable(ks)
  nextKid(ks.vaultKeys)
  const unlocked = await unlockKeyset(ks, password, sk, progress)
  const retired = new Set(effectiveRetiredKids(ks, progress))
  const { aukKey, vaultKeys, unlock } = await rewrapAll(ks, unlocked, newPassword, newSk, fixed, true, retired)
  return addVaultKey(ks, vaultKeys, unlock, unlocked, aukKey, fixed, retired)
}

export type { RekeyCompletion } from './completion'

/**
 * "Lost a device", final step (§5.7): remove every retired vault key (the
 * keyset's flags ∪ the device's sticky set). Only with a report that
 * `verifyRekeyComplete` issued in this process, for THIS re-key, that found
 * everything re-keyed; a hand-built object is refused (`rekey_incomplete`).
 */
export function dropRetiredKeys(json: unknown, completion: RekeyCompletion, progress: KeysetProgress): Keyset {
  const ks = parseKeyset(json)
  assertWritable(ks)
  if (!isIssuedCompletion(completion)) fail('rekey_incomplete', 'not a report issued by verifyRekeyComplete')
  if (!completion.complete || completion.problems.length > 0 || completion.rekeyKid !== ks.activeKid)
    fail('rekey_incomplete', completion.problems.slice(0, 3).join('; ') || 'completion report is for another re-key')
  checkKeysetProgress(ks, progress)
  const retired = new Set(effectiveRetiredKids(ks, progress))
  return { ...ks, vaultKeys: ks.vaultKeys.filter((e) => !retired.has(e.kid)) }
}
