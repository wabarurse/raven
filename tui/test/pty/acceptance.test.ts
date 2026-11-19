import { Database } from "bun:sqlite";
import { expect, test } from "bun:test";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { SCHEMA_VERSION, Store } from "../../src/store/repo";
import { keys, quit, relaunchAndRead, seedNotes, start, startAndWrite, tempDirs } from "../kit/ptyMain";
import type { TempData } from "../kit/tempData";

const temp = tempDirs();

const socketsOf = (pid: number): string => {
  const out = Bun.spawnSync(["lsof", "-a", "-n", "-P", "-i", "-p", String(pid)]);
  return new TextDecoder().decode(out.stdout).trim();
};

type Row = Record<string, unknown>;
const describe = (path: string): { userVersion: unknown; tables: Record<string, Row[]>; indexes: Record<string, unknown[]> } => {
  const db = new Database(path, { readonly: true });
  try {
    const names = (kind: string): string[] =>
      db.query<{ name: string }, [string]>("SELECT name FROM sqlite_master WHERE type = ?1 AND name NOT LIKE 'sqlite_%' ORDER BY name").all(kind).map((r) => r.name);
    const tables: Record<string, Row[]> = {};
    for (const t of names("table")) {
      tables[t] = db.query<Row, []>(`PRAGMA table_info(${t})`).all();
    }
    const indexes: Record<string, unknown[]> = {};
    for (const i of names("index")) {
      indexes[i] = db.query<{ name: unknown }, []>(`PRAGMA index_info(${i})`).all().map((r) => r.name);
    }
    const version = db.query<{ user_version: number }, []>("PRAGMA user_version").get();
    return { userVersion: version?.user_version ?? null, tables, indexes };
  } finally {
    db.close();
  }
};

const notesOf = (data: TempData): { title: string; content: string }[] => {
  const opened = Store.open(data.dbPath());
  if (!opened.ok) {
    throw new Error("the database opens");
  }
  const notes = opened.data.listNotes();
  opened.data.close();
  return notes;
};

test("create, type, quit, relaunch and the text is there", async () => {
  const data = temp();
  const s = await startAndWrite(data, "written in a real terminal");
  expect(s.screen()).toContain("live preview  5 words");
  expect(socketsOf(s.pid())).toBe("");
  await quit(s);
  expect(await s.waitExit()).toBe(0);
  expect(await relaunchAndRead(data, "written in a real terminal")).toContain("new note (1)");
  const golden: unknown = JSON.parse(readFileSync(join(import.meta.dir, "..", "..", "golden", "expected", "schema.json"), "utf8"));
  const ours = describe(data.dbPath());
  expect(ours.userVersion).toBe(SCHEMA_VERSION);
  expect(golden).toMatchObject({ userVersion: ours.userVersion, tables: ours.tables, indexes: ours.indexes });
  const notes = notesOf(data);
  expect(notes.map((n) => [n.title, n.content])).toEqual([["new note (1)", "written in a real terminal"]]);
  const files = readdirSync(data.path).filter((n) => !n.endsWith("-wal") && !n.endsWith("-shm")).sort();
  expect(files).toEqual(["blobs", "locks", "logs", "raven.db", "settings.toml", "state.json", "undo"]);
}, 30_000);

test("autosave writes while the app is still running", async () => {
  const data = temp();
  const s = await startAndWrite(data, "saved after a pause");
  const deadline = Date.now() + 10_000;
  while (notesOf(data)[0]?.content !== "saved after a pause") {
    if (Date.now() > deadline) {
      throw new Error("the text was not saved");
    }
    await Bun.sleep(50);
  }
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 30_000);

test("mouse reports and bracketed paste reach the app", async () => {
  const data = temp();
  seedNotes(data, [["alpha", "first note"], ["beta", "second note"]]);
  const s = start(data, 100, 30);
  const screen = await s.waitForText("alpha");
  const row = screen.split("\n").findIndex((l) => l.includes("alpha"));
  s.send(keys.click(4, row));
  s.send(keys.click(4, row));
  await s.waitForText("first note");
  s.send(keys.CTRL_END);
  s.send(keys.paste(" and a pasted line\nwith [brackets]"));
  const after = await s.waitForText("with [brackets]");
  expect(after).toContain("first note and a pasted line");
  expect(after).not.toContain("[brackets]]");
  await quit(s);
  expect(await s.waitExit()).toBe(0);
  expect(notesOf(data).find((n) => n.title === "alpha")?.content).toBe("first note and a pasted line\nwith [brackets]");
}, 30_000);
