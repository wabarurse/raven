/**
 * The WebCrypto adapter. Every primitive comes from `crypto.subtle` (PBKDF2,
 * HKDF, AES-GCM, SHA-256) and `getRandomValues`; nothing here is a home-made
 * primitive. The standard `globalThis.crypto` exists in WKWebView, Playwright
 * WebKit and node ≥ 20, so apps normally configure nothing; `configureCrypto`
 * lets a host inject another WebCrypto (the same pattern as `configureSync`).
 */
export type CryptoProvider = {
  subtle: SubtleCrypto
  getRandomValues: <T extends ArrayBufferView>(array: T) => T
}

let provider: CryptoProvider | null = null

export function configureCrypto(p: CryptoProvider | null): void {
  provider = p
}

export function getProvider(): CryptoProvider {
  if (provider) return provider
  const c = (globalThis as { crypto?: Crypto }).crypto
  if (!c?.subtle || !c.getRandomValues) throw new Error('no WebCrypto: call configureCrypto() at app startup')
  return { subtle: c.subtle, getRandomValues: (a) => c.getRandomValues(a) }
}

export const subtle = (): SubtleCrypto => getProvider().subtle

export function randomBytes(n: number): Uint8Array {
  const b = new Uint8Array(n)
  getProvider().getRandomValues(b)
  return b
}
