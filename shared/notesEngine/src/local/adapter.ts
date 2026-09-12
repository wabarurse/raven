/**
 * Framework-agnostic local-first core (plan 2026-07-10-local-first-notes-sync).
 *
 * The engine reads/writes an on-device SQLite mirror and a blob cache through
 * these injected interfaces, so the same notes/files logic runs on mobile
 * (expo-sqlite + expo-file-system) and desktop (better-sqlite3 in Electron main
 * over IPC + a userData blob dir). Nothing here imports a platform module — the
 * app calls `configureSync(...)` once at startup with concrete implementations.
 */

export type SqlParam = string | number | null

/** Minimal async SQLite surface. Async is the common denominator: desktop calls
 *  cross an IPC boundary; mobile's synchronous expo-sqlite is trivially wrapped. */
export interface SqlAdapter {
  all<T>(sql: string, params?: SqlParam[]): Promise<T[]>
  get<T>(sql: string, params?: SqlParam[]): Promise<T | undefined>
  run(sql: string, params?: SqlParam[]): Promise<void>
  /** Apply many statements atomically (one transaction). */
  batch(ops: { sql: string; params?: SqlParam[] }[]): Promise<void>
  /** Run a multi-statement script (migrations). */
  execScript(sql: string): Promise<void>
}

/** Local blob cache mirroring the server's MinIO key layout (files/{id}/...). */
export interface BlobStore {
  has(rel: string): Promise<boolean>
  /** Download a remote URL into the cache at `rel`. */
  downloadFromUrl(url: string, rel: string): Promise<void>
  writeBytes(rel: string, bytes: Uint8Array): Promise<void>
  readBytes(rel: string): Promise<Uint8Array | null>
  /** Upload the cached blob at `rel` to `url` via PUT (raw bytes). */
  uploadTo(url: string, rel: string, contentType: string): Promise<void>
  /** A URI the UI can render directly (file:// on mobile, custom protocol on desktop). */
  localUri(rel: string): string
  remove(rel: string): Promise<void>
}

export type SyncConfig = {
  sql: SqlAdapter
  blobs: BlobStore
  baseUrl: string
  randomUUID: () => string
  /** Called after a pull applies server changes, so the app can refetch. */
  onRemoteChange?: () => void
  /** Read raw bytes from a platform URI (mobile file:// / content:// uploads). */
  readUriBytes?: (uri: string) => Promise<Uint8Array>
}

let config: SyncConfig | null = null

export function configureSync(c: SyncConfig): void {
  config = c
}

export function isConfigured(): boolean {
  return config !== null
}

function require_(): SyncConfig {
  if (!config) throw new Error('sync engine not configured — call configureSync() at app startup')
  return config
}

export const getSql = (): SqlAdapter => require_().sql
export const getBlobs = (): BlobStore => require_().blobs
export const getBaseUrl = (): string => require_().baseUrl
export const newUUID = (): string => require_().randomUUID()
export const notifyRemoteChange = (): void => require_().onRemoteChange?.()
export const getReadUriBytes = (): ((uri: string) => Promise<Uint8Array>) | undefined =>
  require_().readUriBytes

let lastWriteTime = 0
export function nowISO(): string {
  lastWriteTime = Math.max(Date.now(), lastWriteTime + 1)
  return new Date(lastWriteTime).toISOString()
}

// --- sync_state key/value cursor -------------------------------------------

export async function getSyncState(key: string): Promise<string | null> {
  const row = await getSql().get<{ value: string }>(
    'SELECT value FROM sync_state WHERE key = ?',
    [key],
  )
  return row?.value ?? null
}

export async function setSyncState(key: string, value: string): Promise<void> {
  await getSql().run(
    'INSERT INTO sync_state (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value',
    [key, value],
  )
}
