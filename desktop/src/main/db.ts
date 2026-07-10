import { app } from 'electron'
import { join } from 'path'
import Database from 'better-sqlite3'

/**
 * On-device SQLite mirror for the local-first sync engine (plan 2026-07-10).
 * SQLite can't run in the renderer, so it lives here in the main process and is
 * reached over IPC (see index.ts / preload). better-sqlite3 is synchronous;
 * the renderer-side SqlAdapter wraps each call in a resolved promise.
 */

export type SqlParam = string | number | null

let db: Database.Database | null = null

export function getDb(): Database.Database {
  if (db) return db
  // IS_DEV isolates dev data into a separate SQLite file so dev writes never
  // land in the prod-named DB (see WAB-6 local-testing).
  const name = process.env.IS_DEV === 'true' ? 'twozero-dev.db' : 'twozero.db'
  const file = join(app.getPath('userData'), name)
  db = new Database(file)
  db.pragma('journal_mode = WAL')
  db.pragma('foreign_keys = ON')
  return db
}

export function dbAll(sql: string, params: SqlParam[] = []): unknown[] {
  return getDb().prepare(sql).all(...params)
}

export function dbGet(sql: string, params: SqlParam[] = []): unknown {
  // `.get` throws on statements that don't return rows; PRAGMA reads are fine.
  return getDb().prepare(sql).get(...params)
}

export function dbRun(sql: string, params: SqlParam[] = []): void {
  getDb().prepare(sql).run(...params)
}

export function dbBatch(ops: { sql: string; params?: SqlParam[] }[]): void {
  const database = getDb()
  const apply = database.transaction((batch: { sql: string; params?: SqlParam[] }[]) => {
    for (const op of batch) database.prepare(op.sql).run(...(op.params ?? []))
  })
  apply(ops)
}

export function dbExecScript(sql: string): void {
  getDb().exec(sql)
}
