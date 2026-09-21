import {
  configureSync,
  initSyncEngine,
  startAutoSync,
  syncNow,
  type BlobStore,
  type SqlAdapter,
} from '@notes-engine'
import { queryClient } from './queryClient'

// window.sync is exposed by the preload bridge (src/preload/index.ts).
type SqlParam = string | number | null
type SyncBridge = {
  db: {
    all: <T>(sql: string, params?: SqlParam[]) => Promise<T[]>
    get: <T>(sql: string, params?: SqlParam[]) => Promise<T | undefined>
    run: (sql: string, params?: SqlParam[]) => Promise<void>
    batch: (ops: { sql: string; params?: SqlParam[] }[]) => Promise<void>
    execScript: (sql: string) => Promise<void>
  }
  blob: {
    has: (rel: string) => Promise<boolean>
    writeBytes: (rel: string, bytes: Uint8Array) => Promise<void>
    readBytes: (rel: string) => Promise<Uint8Array | null>
    downloadFromUrl: (url: string, rel: string) => Promise<void>
    uploadTo: (url: string, rel: string, contentType: string) => Promise<void>
    remove: (rel: string) => Promise<void>
  }
}
declare global {
  interface Window {
    testApiBaseUrl?: string
    twozeroHeadless?: boolean
    /** Installed memory in GB (preload). */
    twozeroMemoryGB?: number
    sync: SyncBridge
  }
}

// Must match main/blobs.ts blobLocalUri so the protocol handler resolves it.
function blobLocalUri(rel: string): string {
  return `twozero-blob://local/${rel.split('/').map(encodeURIComponent).join('/')}`
}

/**
 * Initialise the local-first engine against the main-process SQLite + blob
 * cache (over IPC), run migrations, then start background sync. Call once,
 * before rendering, so hooks find a migrated DB.
 */
export async function bootstrapSync(baseUrl: string): Promise<void> {
  const bridge = window.sync

  const sql: SqlAdapter = {
    all: (s, p) => bridge.db.all(s, p),
    get: async (s, p) => (await bridge.db.get(s, p)) ?? undefined,
    run: (s, p) => bridge.db.run(s, p),
    batch: (ops) => bridge.db.batch(ops),
    execScript: (s) => bridge.db.execScript(s),
  }

  const blobs: BlobStore = {
    has: (rel) => bridge.blob.has(rel),
    downloadFromUrl: (url, rel) => bridge.blob.downloadFromUrl(url, rel),
    writeBytes: (rel, bytes) => bridge.blob.writeBytes(rel, bytes),
    readBytes: async (rel) => (await bridge.blob.readBytes(rel)) ?? null,
    uploadTo: (url, rel, ct) => bridge.blob.uploadTo(url, rel, ct),
    localUri: blobLocalUri,
    remove: (rel) => bridge.blob.remove(rel),
  }

  configureSync({
    sql,
    blobs,
    baseUrl,
    randomUUID: () => crypto.randomUUID(),
    onRemoteChange: () => {
      window.dispatchEvent(new Event('twozero:attachments-changed'))
      queryClient.invalidateQueries({ queryKey: ['notes'] })
      queryClient.invalidateQueries({ queryKey: ['files'] })
    },
  })

  await initSyncEngine()
  startAutoSync()

  // Catch up promptly when the window regains focus.
  window.addEventListener('focus', () => void syncNow())
}
