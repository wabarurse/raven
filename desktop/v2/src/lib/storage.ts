// localStorage that never throws (private windows, cleared site data): every
// read falls back, every write is best-effort.

export function readString(key: string): string | null {
  try { return localStorage.getItem(key) } catch { return null }
}

export function writeString(key: string, value: string): void {
  try { localStorage.setItem(key, value) } catch { /* best-effort */ }
}

export function removeKey(key: string): void {
  try { localStorage.removeItem(key) } catch { /* best-effort */ }
}

export function readJson<T>(key: string, fallback: T): T {
  try { return JSON.parse(readString(key) ?? 'null') ?? fallback } catch { return fallback }
}

export function writeJson(key: string, value: unknown): void {
  writeString(key, JSON.stringify(value))
}
