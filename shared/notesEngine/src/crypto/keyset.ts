/**
 * The keyset (SPEC.md §5): the only key material the server stores. Format 1
 * keeps each unlock method's parameters under `unlock.<method>` and each vault
 * key's wrapped copies under `wrapped.<method>`. Version 1 defines one method,
 * `2skd` (password + Secret Key). A later recovery code (owner decision D10)
 * would add `unlock.recovery` and `wrapped.recovery` beside it; readers ignore
 * methods they don't know, so that is an addition, not a format change.
 */
import { CryptoError, fail } from './errors'
import { fromBase64, toBase64, utf8 } from './bytes'
import { aesKey, KEY_LEN, NONCE_LEN, open, seal, TAG_LEN } from './primitives'
import { randomBytes } from './provider'
import { deriveAuk, KDF_ALG, KDF_SALT_LEN, PBKDF2_ITERATIONS, PBKDF2_MAX_ITERATIONS, PBKDF2_MIN_ITERATIONS } from './kdf'
import { isAccountId, type SecretKey } from './secretKey'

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
  /** method → base64(nonce‖ct‖tag) of the 32-byte vault key. */
  wrapped: { [METHOD_2SKD]: string } & Record<string, string>
}
export type Keyset = {
  format: 1
  accountId: string
  /** method → parameters. Unknown methods are kept and ignored. */
  unlock: { [METHOD_2SKD]: { kdf: Pbkdf2Params } } & Record<string, unknown>
  vaultKeys: VaultKeyEntry[]
  activeKid: number
  /** Server-read fields (plan §3.3). The crypto never depends on them. */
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
  constructor(accountId: string, activeKid: number, keys: Map<number, CryptoKey>) {
    if (!keys.has(activeKid)) fail('invalid_argument', 'active kid missing')
    this.accountId = accountId
    this.activeKid = activeKid
    this.#keys = keys
  }
  kids(): number[] {
    return [...this.#keys.keys()].sort((a, b) => a - b)
  }
  key(kid: number): CryptoKey {
    const k = this.#keys.get(kid)
    if (!k) fail('unknown_kid', `kid ${kid}`)
    return k
  }
}

/** Rebuild a Vault from raw vault keys (e.g. read back from the Keychain, plan D4). */
export async function vaultFromRawKeys(accountId: string, activeKid: number, raw: Map<number, Uint8Array>): Promise<Vault> {
  const keys = new Map<number, CryptoKey>()
  for (const [kid, bytes] of raw) {
    if (!validKid(kid)) fail('invalid_argument', 'kid')
    keys.set(kid, await aesKey(bytes, false))
  }
  return new Vault(accountId, activeKid, keys)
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
export function parseKeyset(json: unknown): Keyset {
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
  for (const e of json.vaultKeys) {
    if (!isObj(e) || !validKid(e.kid) || seen.has(e.kid)) fail('bad_keyset', 'vaultKeys[].kid')
    seen.add(e.kid)
    if (typeof e.createdAt !== 'string') fail('bad_keyset', 'vaultKeys[].createdAt')
    if (!isObj(e.wrapped)) fail('bad_keyset', 'vaultKeys[].wrapped')
    b64Len(e.wrapped[METHOD_2SKD], WRAPPED_LEN, 'vaultKeys[].wrapped.2skd')
  }
  if (!validKid(json.activeKid) || !seen.has(json.activeKid)) fail('bad_keyset', 'activeKid')
  if (!STATES.includes(json.state as KeysetState)) fail('bad_keyset', 'state')
  if (!Number.isInteger(json.minClient) || (json.minClient as number) < 1) fail('bad_keyset', 'minClient')
  if (!Number.isInteger(json.revision) || (json.revision as number) < 0) fail('bad_keyset', 'revision')
  return json as unknown as Keyset
}

export type UnlockResult = {
  vault: Vault
  /** Raw vault keys for the Keychain (D4). Callers should `fill(0)` them once stored. */
  rawKeys: Map<number, Uint8Array>
}

async function unwrapAll(ks: Keyset, auk: Uint8Array): Promise<UnlockResult> {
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
  return { vault: new Vault(ks.accountId, ks.activeKid, keys), rawKeys }
}

/** Password + Secret Key → vault. `unlock_failed` when either secret is wrong (they're indistinguishable). */
export async function unlockKeyset(json: unknown, password: string, sk: SecretKey): Promise<UnlockResult> {
  const ks = parseKeyset(json)
  if (sk.accountId !== ks.accountId) fail('wrong_account', 'this Secret Key belongs to another account')
  const kdf = ks.unlock[METHOD_2SKD].kdf
  const auk = await deriveAuk(password, sk, fromBase64(kdf.salt), kdf.iterations)
  try {
    return await unwrapAll(ks, auk)
  } finally {
    auk.fill(0)
  }
}

export type CreateOptions = {
  state?: KeysetState
  createdAt?: string
  /** Vectors only: fixed randomness. */
  salt?: Uint8Array
  vaultKey?: Uint8Array
  nonce?: Uint8Array
  iterations?: number
}

async function wrap(auk: CryptoKey, accountId: string, kid: number, vk: Uint8Array, nonce: Uint8Array): Promise<string> {
  return toBase64(await seal(auk, nonce, vk, keysetAad(METHOD_2SKD, accountId, kid)))
}

/** First-device setup: new kdf salt, new vault key `kid 1`. */
export async function createKeyset(password: string, sk: SecretKey, opts: CreateOptions = {}): Promise<{ keyset: Keyset } & UnlockResult> {
  const salt = opts.salt ?? randomBytes(KDF_SALT_LEN)
  const iterations = opts.iterations ?? PBKDF2_ITERATIONS
  const vk = opts.vaultKey ?? randomBytes(KEY_LEN)
  if (vk.length !== KEY_LEN) fail('invalid_argument', 'vault key length')
  const auk = await deriveAuk(password, sk, salt, iterations)
  const aukKey = await aesKey(auk)
  auk.fill(0)
  const keyset: Keyset = {
    format: KEYSET_FORMAT,
    accountId: sk.accountId,
    unlock: { [METHOD_2SKD]: { kdf: { alg: KDF_ALG, iterations, salt: toBase64(salt) } } },
    vaultKeys: [
      {
        kid: 1,
        createdAt: opts.createdAt ?? new Date().toISOString(),
        wrapped: { [METHOD_2SKD]: await wrap(aukKey, sk.accountId, 1, vk, opts.nonce ?? randomBytes(NONCE_LEN)) },
      },
    ],
    activeKid: 1,
    state: opts.state ?? 'migrating',
    minClient: 1,
    revision: 0,
  }
  const vault = await vaultFromRawKeys(sk.accountId, 1, new Map([[1, vk]]))
  return { keyset, vault, rawKeys: new Map([[1, vk]]) }
}

/**
 * Re-wrap every vault key under a new password and/or Secret Key with a fresh
 * kdf salt (plan §2.7 "password change"). No item data changes. The Secret Key
 * must keep the account id. Other unlock methods and their wraps (none in v1)
 * are kept as they are: they wrap the same vault keys under a different secret.
 */
export async function changeSecrets(
  json: unknown,
  password: string,
  sk: SecretKey,
  newPassword: string,
  newSk: SecretKey,
  opts: { salt?: Uint8Array; nonces?: Uint8Array[] } = {},
): Promise<{ keyset: Keyset } & UnlockResult> {
  const ks = parseKeyset(json)
  if (newSk.accountId !== ks.accountId) fail('invalid_argument', 'a new Secret Key keeps the account id')
  const unlocked = await unlockKeyset(ks, password, sk)
  const salt = opts.salt ?? randomBytes(KDF_SALT_LEN)
  const iterations = ks.unlock[METHOD_2SKD].kdf.iterations < PBKDF2_ITERATIONS ? PBKDF2_ITERATIONS : ks.unlock[METHOD_2SKD].kdf.iterations
  const auk = await deriveAuk(newPassword, newSk, salt, iterations)
  const aukKey = await aesKey(auk)
  auk.fill(0)
  const vaultKeys: VaultKeyEntry[] = []
  for (const [i, e] of ks.vaultKeys.entries()) {
    const vk = unlocked.rawKeys.get(e.kid)!
    vaultKeys.push({ ...e, wrapped: { ...e.wrapped, [METHOD_2SKD]: await wrap(aukKey, ks.accountId, e.kid, vk, opts.nonces?.[i] ?? randomBytes(NONCE_LEN)) } })
  }
  const keyset: Keyset = { ...ks, unlock: { ...ks.unlock, [METHOD_2SKD]: { kdf: { alg: KDF_ALG, iterations, salt: toBase64(salt) } } }, vaultKeys }
  return { keyset, ...unlocked }
}

/** Key rotation (plan §2.7): add vault key `max(kid)+1` and make it active. Items move over through the re-encrypt path later. */
export async function rotateVaultKey(
  json: unknown,
  password: string,
  sk: SecretKey,
  opts: { vaultKey?: Uint8Array; nonce?: Uint8Array; createdAt?: string } = {},
): Promise<{ keyset: Keyset } & UnlockResult> {
  const ks = parseKeyset(json)
  if (sk.accountId !== ks.accountId) fail('wrong_account')
  const kdf = ks.unlock[METHOD_2SKD].kdf
  const auk = await deriveAuk(password, sk, fromBase64(kdf.salt), kdf.iterations)
  try {
    const unlocked = await unwrapAll(ks, auk)
    const kid = Math.max(...ks.vaultKeys.map((e) => e.kid)) + 1
    if (kid > MAX_KID) fail('invalid_argument', 'no kid left')
    const vk = opts.vaultKey ?? randomBytes(KEY_LEN)
    const aukKey = await aesKey(auk)
    const entry: VaultKeyEntry = {
      kid,
      createdAt: opts.createdAt ?? new Date().toISOString(),
      wrapped: { [METHOD_2SKD]: await wrap(aukKey, ks.accountId, kid, vk, opts.nonce ?? randomBytes(NONCE_LEN)) },
    }
    const keyset: Keyset = { ...ks, vaultKeys: [...ks.vaultKeys, entry], activeKid: kid }
    const rawKeys = new Map(unlocked.rawKeys).set(kid, vk)
    return { keyset, rawKeys, vault: await vaultFromRawKeys(ks.accountId, kid, rawKeys) }
  } finally {
    auk.fill(0)
  }
}
