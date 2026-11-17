// Runs the TypeScript originals and writes what they produce; the Rust ports are tested against
// these files. Bundled and run by run.mjs — never imported by the app. One section per ported
// module: add a function below and a line in `main` when a phase ports another one.
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { workspace } from './workspace'
import { graph } from './graph'
import { MIGRATIONS } from '../../shared/notesEngine/src/local/schema'
import { backfillTitlesSql, nextTitleSql } from '../../shared/notesEngine/src/local/titles'
import { dateGroups } from './dateGroups'
import { editor } from './editor'
import { shareLinks } from './shareLinks'
import { appLinks } from './appLinks'
import { knowledge } from './knowledge'
import { refine } from './refine'
import { exportHtml } from './exportHtml'
import { graphSim } from './graphSim'
import { rename } from './rename'
import { tables } from './tables'
import { attachments } from './attachments'

const [casesDir, outDir] = process.argv.slice(2)
if (!casesDir || !outDir) throw new Error('usage: generate <cases dir> <output dir>')
mkdirSync(outDir, { recursive: true })

const cases = <T>(name: string): T => JSON.parse(readFileSync(join(casesDir, `${name}.json`), 'utf8')) as T
const write = (name: string, value: unknown): void =>
  writeFileSync(join(outDir, `${name}.json`), `${JSON.stringify(value, null, 2)}\n`)

type TitleKind = 'note' | 'hnote'
type TitleCase = { name: string; kind: TitleKind; rows: { id: string; title: string | null; created_at: string }[] }

// shared/notesEngine/src/local/titles.ts
function titles(): unknown {
  const kinds: TitleKind[] = ['note', 'hnote']
  return {
    sql: Object.fromEntries(kinds.map(kind => [kind, { next: nextTitleSql(kind), backfill: backfillTitlesSql(kind) }])),
    cases: cases<TitleCase[]>('titles').map(({ name, kind, rows }) => {
      const db = new DatabaseSync(':memory:')
      db.exec(`CREATE TABLE ${kind}s (id TEXT PRIMARY KEY, title TEXT, created_at TEXT NOT NULL, dirty INTEGER NOT NULL DEFAULT 0)`)
      const insert = db.prepare(`INSERT INTO ${kind}s (id, title, created_at) VALUES (?, ?, ?)`)
      for (const row of rows) insert.run(row.id, row.title, row.created_at)
      const next = db.prepare(`SELECT ${nextTitleSql(kind)} AS title`).get()?.title
      db.exec(backfillTitlesSql(kind))
      const after = db.prepare(`SELECT id, title, dirty FROM ${kind}s ORDER BY id`).all()
      db.close()
      return { name, next, after }
    }),
  }
}

type SchemaCase = { notes: Record<string, string | number>[]; sync_state: Record<string, string>[] }

function describe(db: DatabaseSync): unknown {
  const names = (type: string): string[] =>
    db.prepare("SELECT name FROM sqlite_master WHERE type = ? AND name NOT LIKE 'sqlite_%' ORDER BY name").all(type).map(row => String(row.name))
  return {
    userVersion: db.prepare('PRAGMA user_version').get()?.user_version,
    tables: Object.fromEntries(names('table').map(table => [table, db.prepare(`PRAGMA table_info(${table})`).all()])),
    indexes: Object.fromEntries(names('index').map(index => [index, db.prepare(`PRAGMA index_info(${index})`).all().map(row => row.name)])),
  }
}

function insertRows(db: DatabaseSync, table: string, rows: Record<string, string | number>[]): void {
  for (const row of rows) {
    const columns = Object.keys(row)
    db.prepare(`INSERT INTO ${table} (${columns.join(', ')}) VALUES (${columns.map(() => '?').join(', ')})`).run(...Object.values(row))
  }
}

// shared/notesEngine/src/local/schema.ts — the same loop as `migrate`, without the async adapter.
function schema(): unknown {
  const fresh = new DatabaseSync(':memory:')
  MIGRATIONS.forEach((migration, i) => fresh.exec(`${migration}; PRAGMA user_version = ${i + 1}`))
  const described = describe(fresh)
  fresh.close()

  const seed = cases<SchemaCase>('schema')
  const old = new DatabaseSync(':memory:')
  old.exec(`${MIGRATIONS[0]}; PRAGMA user_version = 1`)
  insertRows(old, 'notes', seed.notes)
  insertRows(old, 'sync_state', seed.sync_state)
  MIGRATIONS.slice(1).forEach((migration, i) => old.exec(`${migration}; PRAGMA user_version = ${i + 2}`))
  const upgraded = {
    userVersion: old.prepare('PRAGMA user_version').get()?.user_version,
    notes: old.prepare('SELECT * FROM notes ORDER BY id').all(),
    syncState: old.prepare('SELECT * FROM sync_state ORDER BY key').all(),
  }
  old.close()
  return { migrations: MIGRATIONS, ...described, upgraded }
}

async function main(): Promise<void> {
  write('titles', titles())
  write('schema', schema())
  write('editor', editor(cases('editor')))
  write('dateGroups', dateGroups(cases('dateGroups')))
  write('workspace', workspace(cases('workspace')))
  write('graph', graph(cases('graph')))
  write('appLinks', appLinks(cases('appLinks')))
  write('shareLinks', await shareLinks(cases('shareLinks')))
  write('knowledge', knowledge(cases('knowledge')))
  write('refine', await refine(cases('refine')))
  write('exportHtml', exportHtml(cases('exportHtml')))
  write('graphSim', graphSim(cases('graphSim')))
  write('rename', await rename(cases('rename')))
  write('tables', tables(cases('tables')))
  write('attachments', attachments(cases('attachments')))
}

await main()
