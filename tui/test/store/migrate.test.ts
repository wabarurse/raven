import { expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, unlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { mode } from "../../src/store/fsx";
import { lockExisting } from "../../src/store/locks";
import { civilFromDays, migrate, migrateIfNeeded, reportLine, stepNamed, STEPS, type Hook, type Step } from "../../src/store/migrate";
import { storeErrorText } from "../../src/store/errors";
import { parseSettings, TEMPLATE } from "../../src/store/settings";
import { State } from "../../src/store/state";
import { ok, err } from "../../src/result";
import * as legacy from "../kit/legacy";
import { must } from "../net/device";

const TABLES = ["notes", "files", "sync_state"];

type Case = { root: string; legacy: legacy.Legacy; base: string; before: Map<string, string>; expected: Array<[string, string[][]]>; expectedDev: Array<[string, string[][]]> };

function makeCase(): Case {
  const root = mkdtempSync(join(tmpdir(), "raven-migrate-"));
  const support = join(root, "Library/Application Support");
  const l = legacy.build(join(support, "com.twozero.tui"));
  const before = legacy.snapshot(l.dir);
  const tableRows = (db: string): Array<[string, string[][]]> => TABLES.map((t) => [t, legacy.rows(join(l.dir, db), t)]);
  return { root, legacy: l, base: join(root, ".raven"), before, expected: tableRows("twozero.db"), expectedDev: tableRows("twozero-dev.db") };
}

const noHook: Hook = () => ok(null);

function crashAt(at: Step): Hook {
  return (step) => (step === at ? err("killed") : ok(null));
}

function keptAs(c: Case): string {
  const parent = dirname(c.legacy.dir);
  const found = readdirSync(parent).filter((n) => n.startsWith("com.twozero.tui.migrated-"));
  expect(found.length).toBe(1);
  return join(parent, found[0] ?? "");
}

function assertMoved(c: Case): void {
  const base = c.base;
  expect(existsSync(c.legacy.dir)).toBe(false);
  expect(legacy.snapshot(keptAs(c))).toEqual(c.before);
  expect(existsSync(join(base, ".migrated-from"))).toBe(false);
  for (const [table, rows] of c.expected) {
    expect(legacy.rows(join(base, "raven.db"), table)).toEqual(rows);
  }
  for (const [table, rows] of c.expectedDev) {
    expect(legacy.rows(join(base, "dev/raven.db"), table)).toEqual(rows);
  }
  const notes = c.expected[0]?.[1] ?? [];
  expect(notes.length).toBe(c.legacy.notes);
  expect(notes.filter((r) => r.some((cell) => cell.includes("only in the wal"))).length).toBe(c.legacy.notesInWal);
  const cursor = c.expected[2]?.[1] ?? [];
  expect(cursor.some((r) => (r[0] ?? "").includes("revision_cursor") && (r[1] ?? "").includes(legacy.CURSOR))).toBe(true);
  for (const [relIn, bytes] of c.legacy.blobs) {
    const rel = relIn.replace("blobs-dev/", "dev/blobs/");
    expect(Array.from(readFileSync(join(base, rel)))).toEqual(Array.from(bytes));
  }
  const toml = readFileSync(join(base, "settings.toml"), "utf8");
  const parsed = must(parseSettings(toml)).settings;
  expect(parsed.serverUrl).toBe(legacy.SERVER);
  expect(parsed.apiToken.expose()).toBe(legacy.TOKEN);
  expect(parsed.display.images).toBe("blocks");
  expect([parsed.graph.tags, parsed.graph.attachments, parsed.graph.orphans]).toEqual([false, true, false]);
  expect(toml.split("\n").length).toBe(TEMPLATE.split("\n").length + 1);
  const dev = must(parseSettings(readFileSync(join(base, "dev/settings.toml"), "utf8"))).settings;
  expect([dev.serverUrl, dev.apiToken.expose()]).toEqual([legacy.DEV_SERVER, legacy.DEV_TOKEN]);
  for (const [rel, b64] of legacy.snapshot(base)) {
    expect(Buffer.from(b64, "base64").toString("utf8")).not.toContain(legacy.ANTHROPIC_KEY);
    expect(rel).not.toContain("anthropic");
  }
  const state = must(State.load(join(base, "state.json")));
  expect(state.get("twozero.notes.positions")).toBeDefined();
  expect(state.get("twozero.tui.graphics")).toBeDefined();
  expect(state.get("twozero.graph.settings")).toBeDefined();
  expect(state.get("twozero.notes.sort")).toBe("title");
  for (const dropped of ["twozero.notes.workspace", "twozero.notes.filesWidth", "twozero.notes.modes", "twozero.server", "twozero.tui.images"]) {
    expect(state.get(dropped)).toBeUndefined();
  }
  for (const d of [base, join(base, "blobs"), join(base, "dev")]) {
    expect(mode(d)).toBe(0o700);
  }
  for (const f of ["settings.toml", "state.json", "raven.db", "dev/settings.toml", "dev/raven.db"]) {
    expect(mode(join(base, f))).toBe(0o600);
  }
  expect(readdirSync(dirname(base)).filter((n) => n.includes(".migrating-")).length).toBe(0);
}

function done(c: Case): void {
  rmSync(c.root, { recursive: true, force: true });
}

test("dates are civil", () => {
  expect(civilFromDays(0)).toEqual([1970, 1, 1]);
  expect(civilFromDays(20_407)).toEqual([2025, 11, 15]);
  expect(civilFromDays(11_016)).toEqual([2000, 2, 29]);
});

test("step names round trip", () => {
  for (const s of STEPS) {
    expect(stepNamed(s)).toBe(s);
  }
});

test("the v1 dir moves whole and is kept renamed", () => {
  const c = makeCase();
  expect(legacy.notesWithoutWal(join(c.legacy.dir, "twozero.db"))).toBe(12);
  const outcome = must(migrate(c.legacy.dir, c.base, noHook));
  if (outcome.t !== "migrated") {
    throw new Error(JSON.stringify(outcome));
  }
  expect(outcome.report.counts?.notes).toBe(15);
  expect(outcome.report.devCounts?.notes).toBe(3);
  expect(outcome.report.blobs).toBe(2);
  expect(reportLine(outcome.report)).toContain("15 notes, 1 files");
  expect(outcome.report.notes.some((n) => n.includes("openai_api_key"))).toBe(true);
  assertMoved(c);
  expect(must(migrate(c.legacy.dir, c.base, noHook))).toEqual({ t: "notNeeded" });
  done(c);
});

test("a crash at any step leaves the v1 dir intact and the next start completes", () => {
  for (const step of STEPS) {
    const c = makeCase();
    const r = migrate(c.legacy.dir, c.base, crashAt(step));
    if (r.ok) {
      throw new Error("crashed");
    }
    const text = storeErrorText(r.error);
    if (step === "committed") {
      expect(r.error.t).toBe("migrationUnfinished");
      expect(text.startsWith("the notes are in ~/.raven now")).toBe(true);
      expect(existsSync(join(c.base, "raven.db"))).toBe(true);
      expect(legacy.snapshot(c.legacy.dir)).toEqual(c.before);
      expect(must(migrate(c.legacy.dir, c.base, noHook)).t).toBe("finished");
    } else {
      expect(r.error.t).toBe("migration");
      expect(text).toContain("the old folder was not changed");
      expect(legacy.snapshot(c.legacy.dir)).toEqual(c.before);
      expect(existsSync(c.base)).toBe(false);
      expect(must(migrate(c.legacy.dir, c.base, noHook)).t).toBe("migrated");
    }
    assertMoved(c);
    done(c);
  }
});

test("a v1 app still running refuses the move", () => {
  const c = makeCase();
  const lock = must(lockExisting(join(c.legacy.dir, "lock")));
  if (lock === null || lock === "missing") {
    throw new Error("the v1 app holds it");
  }
  const r = migrate(c.legacy.dir, c.base, noHook);
  expect(!r.ok && r.error.t === "legacyInUse").toBe(true);
  expect(!r.ok && storeErrorText(r.error).startsWith("raven-tui is still running from the old folder")).toBe(true);
  expect(existsSync(c.base)).toBe(false);
  lock.release();
  expect(legacy.snapshot(c.legacy.dir)).toEqual(c.before);
  expect(must(migrate(c.legacy.dir, c.base, noHook)).t).toBe("migrated");
  assertMoved(c);
  done(c);
});

test("an existing .raven without a database takes the move in", () => {
  const c = makeCase();
  mkdirSync(c.base, { recursive: true });
  writeFileSync(join(c.base, "notes.txt"), "mine");
  expect(must(migrate(c.legacy.dir, c.base, noHook)).t).toBe("migrated");
  expect(readFileSync(join(c.base, "notes.txt"), "utf8")).toBe("mine");
  for (const [table, rows] of c.expected) {
    expect(legacy.rows(join(c.base, "raven.db"), table)).toEqual(rows);
  }
  done(c);
});

test("a wal without its shm still comes across", () => {
  const c = makeCase();
  if (existsSync(join(c.legacy.dir, "twozero.db-shm"))) {
    unlinkSync(join(c.legacy.dir, "twozero.db-shm"));
  }
  const before = legacy.snapshot(c.legacy.dir);
  must(migrate(c.legacy.dir, c.base, noHook));
  expect(legacy.snapshot(keptAs(c))).toEqual(before);
  for (const [table, rows] of c.expected) {
    expect(legacy.rows(join(c.base, "raven.db"), table)).toEqual(rows);
  }
  done(c);
});

test("nothing happens without a v1 dir or with a database already there", () => {
  const root = mkdtempSync(join(tmpdir(), "raven-migrate-"));
  const old = join(root, "old");
  const base = join(root, ".raven");
  expect(must(migrate(old, base, noHook))).toEqual({ t: "notNeeded" });
  expect(existsSync(base)).toBe(false);
  legacy.build(old);
  mkdirSync(base, { recursive: true });
  writeFileSync(join(base, "raven.db"), "");
  const before = legacy.snapshot(old);
  expect(must(migrate(old, base, noHook))).toEqual({ t: "notNeeded" });
  expect(legacy.snapshot(old)).toEqual(before);
  rmSync(root, { recursive: true, force: true });
});

test("a dev run never moves anything", () => {
  const c = makeCase();
  const envDev = { userDataDir: null, isDev: true, legacyDir: c.legacy.dir };
  expect(must(migrateIfNeeded(envDev, c.base, noHook))).toEqual({ t: "notNeeded" });
  expect(legacy.snapshot(c.legacy.dir)).toEqual(c.before);
  expect(existsSync(c.base)).toBe(false);
  mkdirSync(join(c.base, "dev"), { recursive: true });
  expect(must(migrateIfNeeded({ ...envDev, isDev: false }, c.base, noHook)).t).toBe("migrated");
  for (const [table, rows] of c.expected) {
    expect(legacy.rows(join(c.base, "raven.db"), table)).toEqual(rows);
  }
  done(c);
});

test("a database that lives almost entirely in its wal arrives complete", () => {
  const root = mkdtempSync(join(tmpdir(), "raven-migrate-"));
  const old = join(root, "com.twozero.tui");
  const fixture = legacy.buildWalOnly(old, 400);
  expect(statSync(join(old, "twozero.db")).size).toBe(4096);
  expect(statSync(join(old, "twozero.db-wal")).size).toBeGreaterThan(1_000_000);
  expect(existsSync(join(old, "twozero.db-shm"))).toBe(false);
  expect(legacy.notesWithoutWal(join(old, "twozero.db"))).toBe(0);
  const before = legacy.snapshot(old);
  const expected = TABLES.map((t) => legacy.rows(join(old, "twozero.db"), t));
  expect(expected[0]?.length).toBe(fixture.notes);
  const base = join(root, ".raven");
  const outcome = must(migrate(old, base, noHook));
  if (outcome.t !== "migrated") {
    throw new Error(JSON.stringify(outcome));
  }
  expect(outcome.report.counts?.notes).toBe(400);
  TABLES.forEach((t, i) => {
    expect(legacy.rows(join(base, "raven.db"), t)).toEqual(expected[i] ?? []);
  });
  const kept = readdirSync(root).find((n) => n.includes(".migrated-"));
  expect(legacy.snapshot(join(root, kept ?? "missing"))).toEqual(before);
  rmSync(root, { recursive: true, force: true });
});

test("two starts at once move the folder once", async () => {
  const script = join(import.meta.dir, "migrate-once.ts");
  for (let round = 0; round < 6; round++) {
    const c = makeCase();
    const runs = [0, 1].map(() => Bun.spawn(["bun", script, c.legacy.dir, c.base], { stdout: "pipe", stderr: "pipe" }));
    const outs = await Promise.all(runs.map(async (p) => (await new Response(p.stdout).text()).trim()));
    await Promise.all(runs.map((p) => p.exited));
    const moved = outs.filter((o) => o === "migrated").length;
    expect(moved).toBeLessThanOrEqual(1);
    for (const o of outs) {
      expect(["migrated", "notNeeded", "legacyInUse"]).toContain(o);
    }
    if (moved === 0) {
      must(migrate(c.legacy.dir, c.base, noHook));
    }
    assertMoved(c);
    done(c);
  }
}, 60_000);

