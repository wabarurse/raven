import { Database } from "bun:sqlite";
import { expect, test } from "bun:test";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { z } from "zod";
import { MIGRATIONS } from "../../../shared/notesEngine/src/local/schema";
import { SCHEMA_VERSION, Store, isoFromMillis, migrate, userVersion } from "../../src/store/repo";
import { cases, expected } from "./load";

function rows(db: Database, sql: string): unknown[] {
  return db.query(sql).all();
}

function names(db: Database, kind: string): string[] {
  return rows(db, `SELECT name FROM sqlite_master WHERE type = '${kind}' AND name NOT LIKE 'sqlite_%' ORDER BY name`).map((r) => z.object({ name: z.string() }).parse(r).name);
}

function describe(db: Database): unknown {
  const tables: Record<string, unknown> = {};
  for (const t of names(db, "table")) {
    tables[t] = rows(db, `PRAGMA table_info(${t})`);
  }
  const indexes: Record<string, unknown> = {};
  for (const i of names(db, "index")) {
    indexes[i] = rows(db, `PRAGMA index_info(${i})`).map((r) => z.object({ name: z.string() }).parse(r).name);
  }
  return { userVersion: userVersion(db), tables, indexes };
}

const Schema = z.object({
  migrations: z.array(z.string()),
  userVersion: z.number(),
  tables: z.unknown(),
  indexes: z.unknown(),
  upgraded: z.object({ userVersion: z.number(), notes: z.array(z.unknown()), syncState: z.array(z.unknown()) }),
});

test("every migration is the TypeScript text and a fresh database has its schema", () => {
  const golden = expected("schema", Schema);
  expect(MIGRATIONS).toEqual(golden.migrations);
  expect(SCHEMA_VERSION).toBe(golden.migrations.length);
  const db = new Database(":memory:");
  expect(migrate(db).ok).toBe(true);
  const ours = describe(db);
  expect(ours).toEqual({ userVersion: golden.userVersion, tables: golden.tables, indexes: golden.indexes });
});

test("an old database upgrades to the same rows as the TypeScript", () => {
  const golden = expected("schema", Schema);
  const seed = cases("schema", z.object({ notes: z.array(z.record(z.string(), z.unknown())), sync_state: z.array(z.record(z.string(), z.unknown())) }));
  const db = new Database(":memory:");
  db.run(`${MIGRATIONS[0] ?? ""}; PRAGMA user_version = 1`);
  for (const [table, list] of [["notes", seed.notes], ["sync_state", seed.sync_state]] as const satisfies ReadonlyArray<readonly [string, Array<Record<string, unknown>>]>) {
    for (const row of list) {
      const columns = Object.keys(row);
      const values = Object.values(row).map((v) => (typeof v === "string" ? `'${v.replaceAll("'", "''")}'` : JSON.stringify(v)));
      db.run(`INSERT INTO ${table} (${columns.join(", ")}) VALUES (${values.join(", ")})`);
    }
  }
  expect(migrate(db).ok).toBe(true);
  expect(userVersion(db)).toBe(golden.upgraded.userVersion);
  expect(rows(db, "SELECT * FROM notes ORDER BY id")).toEqual(golden.upgraded.notes);
  expect(rows(db, "SELECT * FROM sync_state ORDER BY key")).toEqual(golden.upgraded.syncState);
  const before = rows(db, "SELECT * FROM notes ORDER BY id");
  expect(migrate(db).ok).toBe(true);
  expect(rows(db, "SELECT * FROM notes ORDER BY id")).toEqual(before);
});

const Rename = z.object({
  cases: z.array(
    z.object({
      name: z.string(),
      clock: z.number(),
      notes: z.array(z.object({ id: z.string(), title: z.string(), content: z.string(), deleted: z.boolean().optional() })),
      input: z.array(z.object({ id: z.string(), title: z.string().nullable().optional(), content: z.string().nullable().optional() })),
      steps: z.array(z.object({ returned: z.unknown(), rows: z.array(z.unknown()) })),
    }),
  ),
});

test("a rename leaves the rows the TypeScript leaves", () => {
  const golden = expected("rename", Rename);
  expect(golden.cases.length).toBeGreaterThanOrEqual(11);
  for (const c of golden.cases) {
    const opened = Store.openInMemory();
    if (!opened.ok) {
      throw new Error("opens");
    }
    const store = opened.data;
    store.setClock(() => c.clock);
    c.notes.forEach((row, at) => {
      const made = isoFromMillis(c.clock - 86_400_000 + at * 1000);
      store.db
        .query("INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?1, ?2, ?3, 0, ?4, ?5, ?5, 0)")
        .run(row.id, row.title, row.content, row.deleted === true ? 1 : 0, made);
    });
    c.input.forEach((input, n) => {
      const want = c.steps[n];
      const r = store.updateNote(input.id, { title: input.title ?? null, content: input.content ?? null });
      expect(r.ok).toBe(true);
      const note = r.ok ? r.data : null;
      const returned = note === null ? null : { id: note.id, title: note.title, content: note.content, updatedAt: note.updatedAt };
      expect(JSON.parse(JSON.stringify(returned))).toEqual(want?.returned ?? null);
      expect(rows(store.db, "SELECT id, title, content, is_deleted, updated_at, dirty FROM notes ORDER BY id")).toEqual(want?.rows ?? []);
    });
    store.close();
  }
});

function memoryStore(): Store {
  const opened = Store.openInMemory();
  if (!opened.ok) {
    throw new Error("opens");
  }
  opened.data.setClock(() => 1_794_535_978_898);
  return opened.data;
}

function made(r: { ok: true; data: { id: string } } | { ok: false }): string {
  return r.ok ? r.data.id : "";
}

test("the trash lists, restores and deletes for good", () => {
  const store = memoryStore();
  const a = made(store.createNote({ content: "a" }));
  const b = made(store.createNote({ content: "b" }));
  expect(store.listTrashedNotes()).toEqual([]);
  store.deleteNote(a);
  store.deleteNote(b);
  expect(store.listTrashedNotes().map((n) => n.id)).toEqual([b, a]);
  expect(store.listNotes()).toEqual([]);
  store.restoreNote(a);
  expect(store.listNotes().length).toBe(1);
  store.hardDeleteNote(b);
  expect(store.listTrashedNotes()).toEqual([]);
});

test("stores independent titles and numbers unnamed notes; stamps always increase", () => {
  const store = memoryStore();
  const a = store.createNote({ content: "Body A" });
  const b = store.createNote({ content: "Body B" });
  expect([a.ok ? a.data.title : "", b.ok ? b.data.title : ""]).toEqual(["new note (1)", "new note (2)"]);
  expect(a.ok ? a.data.createdAt : "").toBe("2026-11-13T02:12:58.898Z");
  expect(b.ok ? b.data.createdAt : "").toBe("2026-11-13T02:12:58.899Z");
  const named = made(store.createNote({ title: "Project Atlas", content: "# Different body" }));
  store.updateNote(named, { title: "Renamed" });
  expect(store.getNote(named)?.title).toBe("Renamed");
  store.deleteNote(made(b));
  expect(made(store.createNote({ title: " \t " })) !== "").toBe(true);
  store.updateNote(named, { title: "" });
  expect(store.getNote(named)?.title).toBe("new note (4)");
});

test("a file on disk reopens with its notes and uses WAL", () => {
  const dir = mkdtempSync(join(tmpdir(), "raven-store-"));
  const path = join(dir, "raven.db");
  const first = Store.open(path);
  expect(first.ok).toBe(true);
  const id = first.ok ? made(first.data.createNote({ content: "kept across runs" })) : "";
  if (first.ok) {
    first.data.close();
  }
  const again = Store.open(path);
  expect(again.ok && again.data.getNote(id)?.content).toBe("kept across runs");
  const mode = again.ok ? z.object({ journal_mode: z.string() }).parse(again.data.db.query("PRAGMA journal_mode").get()).journal_mode : "";
  expect(mode).toBe("wal");
});
