import { fetch as expoFetch } from 'expo/fetch'
import * as Crypto from 'expo-crypto'
import { Directory, File, Paths } from 'expo-file-system'
import { openDatabaseSync, type SQLiteDatabase } from 'expo-sqlite'
import {
  configureSync,
  initSyncEngine,
  startAutoSync,
  syncNow,
  type BlobStore,
  type SqlAdapter,
  type SqlParam,
} from '@notes-engine'
import { queryClient } from '@/lib/queryClient'

/**
 * Mobile platform bindings for the local-first sync engine. Notes/files live in
 * their own SQLite file (separate from the hnote engine's hnotes.db) and a blob
 * cache under documentDirectory/files/, mirroring the server's MinIO keys.
 */

let database: SQLiteDatabase | null = null
function db(): SQLiteDatabase {
  if (database) return database
  // EXPO_PUBLIC_IS_DEV isolates dev data into a separate on-device DB (WAB-6).
  const name = process.env.EXPO_PUBLIC_IS_DEV === 'true' ? 'twozero-dev.db' : 'twozero.db'
  database = openDatabaseSync(name)
  database.execSync('PRAGMA journal_mode = WAL')
  database.execSync('PRAGMA foreign_keys = ON')
  return database
}

// expo-sqlite is synchronous; wrap each call in a resolved promise so it
// satisfies the engine's async SqlAdapter (shared with desktop's IPC adapter).
const sql: SqlAdapter = {
  all: async <T>(s: string, p: SqlParam[] = []) => db().getAllSync<T>(s, p as never),
  get: async <T>(s: string, p: SqlParam[] = []) => db().getFirstSync<T>(s, p as never) ?? undefined,
  run: async (s: string, p: SqlParam[] = []) => {
    db().runSync(s, p as never)
  },
  batch: async (ops) => {
    db().withTransactionSync(() => {
      for (const op of ops) db().runSync(op.sql, (op.params ?? []) as never)
    })
  },
  execScript: async (s: string) => db().execSync(s),
}

function fileFor(rel: string): File {
  return new File(Paths.document, rel)
}

function ensureParent(rel: string): void {
  const slash = rel.lastIndexOf('/')
  if (slash <= 0) return
  const parent = new Directory(Paths.document, rel.slice(0, slash))
  if (!parent.exists) parent.create({ intermediates: true })
}

const blobs: BlobStore = {
  has: async (rel) => fileFor(rel).exists,
  downloadFromUrl: async (url, rel) => {
    ensureParent(rel)
    const dest = fileFor(rel)
    if (dest.exists) dest.delete()
    await File.downloadFileAsync(url, dest, { idempotent: true })
  },
  writeBytes: async (rel, bytes) => {
    ensureParent(rel)
    const dest = fileFor(rel)
    if (dest.exists) dest.delete()
    dest.write(bytes)
  },
  readBytes: async (rel) => {
    const f = fileFor(rel)
    return f.exists ? await f.bytes() : null
  },
  uploadTo: async (url, rel, contentType) => {
    const f = fileFor(rel)
    if (!f.exists) return
    // expo/fetch streams native bodies; RN's global fetch can't PUT raw bytes.
    const res = await expoFetch(url, {
      method: 'PUT',
      body: await f.bytes(),
      headers: { 'Content-Type': contentType || 'application/octet-stream' },
    })
    if (!res.ok) throw new Error(`blob upload failed (${res.status}): ${url}`)
  },
  localUri: (rel) => fileFor(rel).uri,
  remove: async (rel) => {
    const f = fileFor(rel)
    if (f.exists) f.delete()
  },
}

/** Configure + migrate the engine, then start background sync. Call once at root. */
export async function bootstrapSync(baseUrl: string): Promise<void> {
  configureSync({
    sql,
    blobs,
    baseUrl,
    randomUUID: () => Crypto.randomUUID(),
    readUriBytes: async (uri) => await new File(uri).bytes(),
    onRemoteChange: () => {
      queryClient.invalidateQueries({ queryKey: ['notes'] })
      queryClient.invalidateQueries({ queryKey: ['files'] })
    },
  })
  await initSyncEngine()
  startAutoSync()
}

export { syncNow }
