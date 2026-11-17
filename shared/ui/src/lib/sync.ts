import { authHeadersFor, configureSync, initSyncEngine, startAutoSync, syncNow, type BlobStore, type SqlAdapter } from '@notes-engine'
import type { Bridge } from './platform'
import { queryCache } from './query.svelte'

/**
 * Initialise the local-first engine against the native SQLite mirror + blob
 * cache, run migrations, then start background sync. Call once, before the
 * first render, so queries find a migrated DB.
 */
export async function bootstrapSync(bridge: Bridge, baseUrl: string, autoSync = true): Promise<void> {
  const sql: SqlAdapter = {
    all: (s, p) => bridge.db.all(s, p),
    get: async (s, p) => (await bridge.db.get(s, p)) ?? undefined,
    run: (s, p) => bridge.db.run(s, p),
    batch: (ops) => bridge.db.batch(ops),
    execScript: (s) => bridge.db.execScript(s),
  }

  const blobs: BlobStore = {
    has: (rel) => bridge.blob.has(rel),
    // The api token rides along only to our own API, never to a presigned URL.
    downloadFromUrl: (url, rel) => bridge.blob.downloadFromUrl(url, rel, authHeadersFor(url, baseUrl)),
    writeBytes: (rel, bytes) => bridge.blob.writeBytes(rel, bytes),
    readBytes: async (rel) => (await bridge.blob.readBytes(rel)) ?? null,
    uploadTo: (url, rel, ct) => bridge.blob.uploadTo(url, rel, ct, authHeadersFor(url, baseUrl)),
    localUri: (rel) => bridge.blob.localUri(rel),
    remove: (rel) => bridge.blob.remove(rel),
  }

  configureSync({
    sql,
    blobs,
    baseUrl,
    randomUUID: () => crypto.randomUUID(),
    onRemoteChange: () => {
      window.dispatchEvent(new Event('twozero:attachments-changed'))
      void queryCache.invalidate(['notes'])
      void queryCache.invalidate(['files'])
    },
  })

  await initSyncEngine()
  if (!autoSync) return
  startAutoSync()

  // Catch up promptly when the window regains focus.
  window.addEventListener('focus', () => void syncNow())
}
