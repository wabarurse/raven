// A SqlAdapter over one native SQLite database, with transactions. The native
// plugin runs each statement on its own; a transaction here holds a queue so
// no other statement lands between BEGIN and COMMIT while its awaits resolve.
import type { SqlAdapter, SqlParam } from '@notes-engine/local/adapter'
import { twozeroNative } from './native'

export type Sql = SqlAdapter & {
  /** Run `fn` inside BEGIN IMMEDIATE … COMMIT (ROLLBACK on throw); `tx` is the only handle usable inside. */
  tx: <T>(fn: (tx: SqlAdapter) => Promise<T>) => Promise<T>
}

/** Serialize every call on `raw` behind one queue and add `tx`. */
export function serialSql(raw: SqlAdapter): Sql {
  let queue: Promise<unknown> = Promise.resolve()
  const enqueue = <T>(fn: () => Promise<T>): Promise<T> => {
    const next = queue.then(fn, fn)
    queue = next.catch(() => {})
    return next
  }
  return {
    all: (sql, params) => enqueue(() => raw.all(sql, params)),
    get: (sql, params) => enqueue(() => raw.get(sql, params)),
    run: (sql, params) => enqueue(() => raw.run(sql, params)),
    batch: (ops) => enqueue(() => raw.batch(ops)),
    execScript: (sql) => enqueue(() => raw.execScript(sql)),
    tx: (fn) => enqueue(async () => {
      await raw.run('BEGIN IMMEDIATE')
      try {
        const result = await fn(raw)
        await raw.run('COMMIT')
        return result
      } catch (error) {
        await raw.run('ROLLBACK').catch(() => {})
        throw error
      }
    }),
  }
}

/** The raw adapter for one database file through the TwozeroNative plugin. */
export function nativeSql(db: string): SqlAdapter {
  const native = twozeroNative()
  return {
    all: async <T>(sql: string, params: SqlParam[] = []) => (await native.dbAll({ db, sql, params })).rows as T[],
    get: async <T>(sql: string, params: SqlParam[] = []) => (await native.dbAll({ db, sql, params })).rows[0] as T | undefined,
    run: (sql, params = []) => native.dbRun({ db, sql, params }),
    batch: (ops) => native.dbBatch({ db, ops }),
    execScript: (sql) => native.dbExec({ db, sql }),
  }
}
