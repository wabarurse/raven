import { Database } from "bun:sqlite";
import { copyFileSync, existsSync, linkSync, readdirSync, readFileSync, renameSync, rmSync, statSync, unlinkSync, writeFileSync } from "node:fs";
import { basename, dirname, join } from "node:path";
import { z } from "zod";
import { err, errorText, ok, type Result } from "../result";
import { ioError, storeErrorText, type StoreError } from "./errors";
import { createDirOwnerOnly, tighten, writeOwnerOnly } from "./fsx";
import { lockExisting, type FileLock } from "./locks";
import { legacyDir, type RunEnv } from "./paths";
import { FILE_NAME, setInText, TEMPLATE } from "./settings";
import { State, STATE_KEYS } from "./state";

const MARKER = ".migrated-from";

export type Step = "locked" | "database" | "blobs" | "settings" | "dev" | "committed";
export const STEPS: Step[] = ["locked", "database", "blobs", "settings", "dev", "committed"];

export function stepNamed(name: string): Step | null {
  return STEPS.find((s) => s === name) ?? null;
}

export type Counts = { notes: number; files: number; syncState: number };

export type Report = {
  from: string;
  to: string;
  keptAs: string;
  counts: Counts | null;
  devCounts: Counts | null;
  blobs: number;
  notes: string[];
};

export function reportLine(r: Report): string {
  const what = r.counts !== null ? `${String(r.counts.notes)} notes, ${String(r.counts.files)} files` : "no notes";
  return `moved raven-tui's data from ${r.from} to ${r.to} (${what}); the old folder is kept as ${r.keptAs}`;
}

export type Outcome = { t: "notNeeded" } | { t: "migrated"; report: Report } | { t: "finished"; keptAs: string };

export type Hook = (step: Step) => Result<null, string>;

const noHook: Hook = () => ok(null);

function isDir(path: string): boolean {
  try {
    return statSync(path).isDirectory();
  } catch {
    return false;
  }
}

function isFile(path: string): boolean {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
}

function migration(message: string): StoreError {
  return { t: "migration", message };
}

function notMoved(e: StoreError): StoreError {
  return e.t === "migration" || e.t === "legacyInUse" ? e : migration(storeErrorText(e));
}

function unfinished(e: StoreError): StoreError {
  return e.t === "migration" ? { t: "migrationUnfinished", message: e.message } : { t: "migrationUnfinished", message: storeErrorText(e) };
}

export function migrateIfNeeded(env: RunEnv, base: string, hook: Hook = noHook): Result<Outcome, StoreError> {
  if (env.isDev) {
    return ok({ t: "notNeeded" });
  }
  const legacy = legacyDir(env);
  if (legacy === null) {
    return ok({ t: "notNeeded" });
  }
  return migrate(legacy, base, hook);
}

function releaseAll(locks: FileLock[]): void {
  for (const l of locks) {
    l.release();
  }
}

export function migrate(legacy: string, base: string, hook: Hook = noHook): Result<Outcome, StoreError> {
  if (!isDir(legacy)) {
    return ok({ t: "notNeeded" });
  }
  if (existsSync(join(base, "raven.db"))) {
    const marker = join(base, MARKER);
    const from = readText(marker);
    if (from !== null && from.trim() === legacy) {
      const locks = lockLegacy(legacy);
      if (!locks.ok) {
        return locks;
      }
      try {
        if (!isDir(legacy) || !existsSync(marker)) {
          return ok({ t: "notNeeded" });
        }
        const kept = renameLegacy(legacy);
        if (!kept.ok) {
          return err(unfinished(kept.error));
        }
        try {
          unlinkSync(marker);
        } catch (e) {
          return err(unfinished(ioError(marker, e)));
        }
        return ok({ t: "finished", keptAs: kept.data });
      } finally {
        releaseAll(locks.data);
      }
    }
    return ok({ t: "notNeeded" });
  }
  const locks = lockLegacy(legacy);
  if (!locks.ok) {
    return locks;
  }
  try {
    if (!isDir(legacy) || existsSync(join(base, "raven.db"))) {
      return ok({ t: "notNeeded" });
    }
    const staged = stage(legacy, base, hook);
    if (!staged.ok) {
      return err(notMoved(staged.error));
    }
    const { staging, report } = staged.data;
    const c = commit(staging, base);
    if (!c.ok) {
      return err(notMoved(c.error));
    }
    const h = hook("committed");
    if (!h.ok) {
      return err(unfinished(migration(`stopped at committed: ${h.error}`)));
    }
    const kept = renameLegacy(legacy);
    if (!kept.ok) {
      return err(unfinished(kept.error));
    }
    report.keptAs = kept.data;
    const marker = join(base, MARKER);
    try {
      unlinkSync(marker);
    } catch (e) {
      return err(unfinished(ioError(marker, e)));
    }
    return ok({ t: "migrated", report });
  } finally {
    releaseAll(locks.data);
  }
}

type Names = { db: string; blobs: string; settings: string; token: string };
const NORMAL: Names = { db: "twozero.db", blobs: "blobs", settings: "settings.json", token: "api-token" };
const DEV: Names = { db: "twozero-dev.db", blobs: "blobs-dev", settings: "settings-dev.json", token: "api-token-dev" };

function stage(legacy: string, base: string, hook: Hook): Result<{ staging: string; report: Report }, StoreError> {
  const parent = dirname(base);
  const baseName = basename(base);
  const made = createDirOwnerOnly(parent);
  if (!made.ok) {
    return made;
  }
  const discarded = discardStaging(parent, baseName);
  if (!discarded.ok) {
    return discarded;
  }
  const staging = join(parent, `${baseName}.migrating-${String(process.pid)}`);
  const s = createDirOwnerOnly(staging);
  if (!s.ok) {
    return s;
  }
  const step = (st: Step): Result<null, StoreError> => {
    const h = hook(st);
    return h.ok ? ok(null) : err(migration(`stopped at ${st}: ${h.error}`));
  };
  let r: Result<null, StoreError> = step("locked");
  if (!r.ok) {
    return r;
  }
  const report: Report = { from: legacy, to: base, keptAs: "", counts: null, devCounts: null, blobs: 0, notes: [] };
  const counts = copyDatabase(join(legacy, NORMAL.db), staging, join(staging, "raven.db"));
  if (!counts.ok) {
    return counts;
  }
  report.counts = counts.data;
  r = step("database");
  if (!r.ok) {
    return r;
  }
  const linked = linkTree(join(legacy, NORMAL.blobs), join(staging, "blobs"));
  if (!linked.ok) {
    return linked;
  }
  report.blobs += linked.data;
  r = step("blobs");
  if (!r.ok) {
    return r;
  }
  r = carrySettings(legacy, staging, NORMAL, report);
  if (!r.ok) {
    return r;
  }
  r = step("settings");
  if (!r.ok) {
    return r;
  }
  const hasDev = [DEV.db, DEV.blobs, DEV.settings, DEV.token].some((n) => existsSync(join(legacy, n)));
  if (hasDev) {
    const devDir = join(staging, "dev");
    r = createDirOwnerOnly(devDir);
    if (!r.ok) {
      return r;
    }
    const dc = copyDatabase(join(legacy, DEV.db), staging, join(devDir, "raven.db"));
    if (!dc.ok) {
      return dc;
    }
    report.devCounts = dc.data;
    const dl = linkTree(join(legacy, DEV.blobs), join(devDir, "blobs"));
    if (!dl.ok) {
      return dl;
    }
    report.blobs += dl.data;
    r = carrySettings(legacy, devDir, DEV, report);
    if (!r.ok) {
      return r;
    }
  }
  r = step("dev");
  if (!r.ok) {
    return r;
  }
  r = writeOwnerOnly(join(staging, MARKER), legacy);
  if (!r.ok) {
    return r;
  }
  return ok({ staging, report });
}

function lockLegacy(legacy: string): Result<FileLock[], StoreError> {
  const held: FileLock[] = [];
  for (const name of ["lock", "lock-dev"]) {
    const r = lockExisting(join(legacy, name));
    if (!r.ok) {
      releaseAll(held);
      return r;
    }
    if (r.data === null) {
      releaseAll(held);
      return err({ t: "legacyInUse", path: legacy });
    }
    if (r.data !== "missing") {
      held.push(r.data);
    }
  }
  return ok(held);
}

function discardStaging(parent: string, baseName: string): Result<null, StoreError> {
  const prefix = `${baseName}.migrating-`;
  let names: string[];
  try {
    names = readdirSync(parent);
  } catch (e) {
    return err(ioError(parent, e));
  }
  for (const name of names) {
    if (name.startsWith(prefix)) {
      const path = join(parent, name);
      try {
        rmSync(path, { recursive: true, force: true });
      } catch (e) {
        return err(ioError(path, e));
      }
    }
  }
  return ok(null);
}

const CountRow = z.object({ n: z.number() });
const SyncRow = z.object({ key: z.string(), value: z.string() });
const VersionRow = z.object({ user_version: z.number() });

export function countsOf(db: Database): Counts {
  const count = (table: string): number => CountRow.parse(db.query(`SELECT COUNT(*) AS n FROM ${table}`).get()).n;
  return { notes: count("notes"), files: count("files"), syncState: count("sync_state") };
}

function syncRows(db: Database): string {
  return JSON.stringify(z.array(SyncRow).parse(db.query("SELECT key, value FROM sync_state ORDER BY key").all()));
}

function version(db: Database): number {
  return VersionRow.parse(db.query("PRAGMA user_version").get()).user_version;
}

function copyDatabase(source: string, staging: string, target: string): Result<Counts | null, StoreError> {
  if (!existsSync(source)) {
    return ok(null);
  }
  const scratchDir = join(staging, ".scratch");
  const made = createDirOwnerOnly(scratchDir);
  if (!made.ok) {
    return made;
  }
  const scratch = join(scratchDir, "v1.db");
  try {
    copyFileSync(source, scratch);
  } catch (e) {
    return err(ioError(source, e));
  }
  const wal = `${source}-wal`;
  if (existsSync(wal)) {
    try {
      copyFileSync(wal, `${scratch}-wal`);
    } catch (e) {
      return err(ioError(wal, e));
    }
  }
  let want: Counts;
  let wantSync: string;
  let wantVersion: number;
  let image: Uint8Array;
  try {
    const copy = new Database(scratch);
    want = countsOf(copy);
    wantSync = syncRows(copy);
    wantVersion = version(copy);
    copy.run("PRAGMA wal_checkpoint(TRUNCATE)");
    copy.run("PRAGMA journal_mode = DELETE");
    image = copy.serialize();
    copy.close();
  } catch (e) {
    return err({ t: "sqlite", message: errorText(e) });
  }
  try {
    writeFileSync(target, image, { mode: 0o600 });
  } catch (e) {
    return err(ioError(target, e));
  }
  try {
    const written = new Database(target);
    const check = z.object({ integrity_check: z.string() }).parse(written.query("PRAGMA integrity_check").get()).integrity_check;
    if (check !== "ok") {
      written.close();
      return err(migration(`the copied database failed its integrity check: ${check}`));
    }
    const got = countsOf(written);
    const same = got.notes === want.notes && got.files === want.files && got.syncState === want.syncState;
    if (!same || syncRows(written) !== wantSync || version(written) !== wantVersion) {
      written.close();
      return err(migration(`the copied database does not match the old one (${JSON.stringify(got)} vs ${JSON.stringify(want)})`));
    }
    written.close();
  } catch (e) {
    return err({ t: "sqlite", message: errorText(e) });
  }
  try {
    rmSync(scratchDir, { recursive: true, force: true });
  } catch (e) {
    return err(ioError(scratchDir, e));
  }
  for (const suffix of ["", "-wal", "-shm"]) {
    const path = `${target}${suffix}`;
    if (existsSync(path)) {
      const t = tighten(path, false);
      if (!t.ok) {
        return t;
      }
    }
  }
  return ok(want);
}

function linkTree(from: string, to: string): Result<number, StoreError> {
  if (!isDir(from)) {
    return ok(0);
  }
  const made = createDirOwnerOnly(to);
  if (!made.ok) {
    return made;
  }
  let done = 0;
  let names: string[];
  try {
    names = readdirSync(from);
  } catch (e) {
    return err(ioError(from, e));
  }
  for (const name of names) {
    const source = join(from, name);
    const target = join(to, name);
    if (isDir(source)) {
      const r = linkTree(source, target);
      if (!r.ok) {
        return r;
      }
      done += r.data;
    } else if (isFile(source)) {
      try {
        linkSync(source, target);
      } catch {
        try {
          copyFileSync(source, target);
        } catch (e) {
          return err(ioError(source, e));
        }
      }
      done += 1;
    }
  }
  return ok(done);
}

const DROPPED = [STATE_KEYS.NOTES_WORKSPACE, STATE_KEYS.NOTES_FILES_WIDTH, STATE_KEYS.NOTES_SORT, STATE_KEYS.NOTES_MODES, "twozero.hnotes.sort"];
const IMAGES_KEY = "twozero.tui.images";

function carrySettings(legacy: string, dir: string, names: Names, report: Report): Result<null, StoreError> {
  let text = TEMPLATE;
  const set = (key: string, value: string): void => {
    const r = setInText(text, key, value);
    if (r.ok) {
      text = r.data;
    } else {
      report.notes.push(`${key} was not carried over: ${r.error}`);
    }
  };
  const old = State.load(join(legacy, names.settings));
  if (old.ok) {
    const state = State.inMemory().movedTo(join(dir, "state.json"));
    for (const [key, value] of Object.entries(old.data.values)) {
      if (key === STATE_KEYS.SERVER) {
        if (typeof value === "string") {
          set("server_url", value);
        }
      } else if (key === IMAGES_KEY) {
        if (typeof value === "string") {
          set("display.images", value === "halfblocks" ? "blocks" : value);
        }
      } else if (!DROPPED.includes(key)) {
        state.set(key, value);
      }
    }
    const graph = old.data.get(STATE_KEYS.GRAPH_SETTINGS);
    if (typeof graph === "object" && graph !== null && !Array.isArray(graph)) {
      const g = z.record(z.string(), z.unknown()).parse(graph);
      for (const name of ["tags", "attachments", "orphans"]) {
        const on = g[name];
        if (typeof on === "boolean") {
          set(`graph.${name}`, String(on));
        }
      }
    }
    if (Object.keys(state.values).length > 0) {
      const s = state.save();
      if (!s.ok) {
        return s;
      }
    }
  } else {
    report.notes.push(`${names.settings} was not carried over: ${storeErrorText(old.error)}`);
  }
  const token = readText(join(legacy, names.token));
  if (token !== null && token.trim().length > 0) {
    set("api_token", token.trim());
  }
  const anthropic = join(legacy, names.db === DEV.db ? "anthropic-api-key-dev" : "anthropic-api-key");
  if (existsSync(anthropic) && !report.notes.some((n) => n.startsWith("refine now uses OpenAI"))) {
    report.notes.push("refine now uses OpenAI: the anthropic key was left behind; add openai_api_key to settings.toml (:settings)");
  }
  return writeOwnerOnly(join(dir, FILE_NAME), text);
}

function readText(path: string): string | null {
  try {
    return readFileSync(path, "utf8");
  } catch {
    return null;
  }
}

function commit(staging: string, base: string): Result<null, StoreError> {
  if (!existsSync(base)) {
    try {
      renameSync(staging, base);
      return ok(null);
    } catch (e) {
      return err(ioError(base, e));
    }
  }
  const m = merge(staging, base);
  if (!m.ok) {
    return m;
  }
  try {
    rmSync(staging, { recursive: true, force: true });
    return ok(null);
  } catch (e) {
    return err(ioError(staging, e));
  }
}

function merge(from: string, into: string): Result<null, StoreError> {
  const made = createDirOwnerOnly(into);
  if (!made.ok) {
    return made;
  }
  let names: string[];
  try {
    names = readdirSync(from);
  } catch (e) {
    return err(ioError(from, e));
  }
  const ordered = [...names.filter((n) => !n.startsWith("raven.db")), ...names.filter((n) => n.startsWith("raven.db"))];
  for (const name of ordered) {
    const source = join(from, name);
    const target = join(into, name);
    if (isDir(source) && isDir(target)) {
      const r = merge(source, target);
      if (!r.ok) {
        return r;
      }
    } else if (!existsSync(target)) {
      try {
        renameSync(source, target);
      } catch (e) {
        return err(ioError(target, e));
      }
    }
  }
  return ok(null);
}

function renameLegacy(legacy: string): Result<string, StoreError> {
  const stem = `${basename(legacy)}.migrated-${today()}`;
  let keptAs = join(dirname(legacy), stem);
  let n = 2;
  while (existsSync(keptAs)) {
    keptAs = join(dirname(legacy), `${stem}-${String(n)}`);
    n += 1;
  }
  try {
    renameSync(legacy, keptAs);
  } catch (e) {
    return err(ioError(legacy, e));
  }
  return ok(keptAs);
}

function today(): string {
  const [y, m, d] = civilFromDays(Math.floor(Date.now() / 86_400_000));
  return `${String(y).padStart(4, "0")}-${String(m).padStart(2, "0")}-${String(d).padStart(2, "0")}`;
}

export function civilFromDays(days: number): [number, number, number] {
  const z = days + 719_468;
  const era = Math.floor(z / 146_097);
  const doe = z - era * 146_097;
  const yoe = Math.floor((doe - Math.floor(doe / 1460) + Math.floor(doe / 36_524) - Math.floor(doe / 146_096)) / 365);
  const doy = doe - (365 * yoe + Math.floor(yoe / 4) - Math.floor(yoe / 100));
  const mp = Math.floor((5 * doy + 2) / 153);
  const day = doy - Math.floor((153 * mp + 2) / 5) + 1;
  const month = mp < 10 ? mp + 3 : mp - 9;
  return [yoe + era * 400 + (month <= 2 ? 1 : 0), month, day];
}
