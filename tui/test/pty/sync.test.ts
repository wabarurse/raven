import { expect, test } from "bun:test";
import { chmodSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { countPending } from "../../src/net/sync";
import { mode } from "../../src/store/fsx";
import { REVISION_CURSOR, Store } from "../../src/store/repo";
import { parseSettings, setSetting } from "../../src/store/settings";
import { FakeApi, noteContent, noteTitle } from "../kit/fakeApi";
import { ex, internetSockets, isLoopbackSocket, keys, notesIn, quit, start, storedContent, tempDirs, until, waitForPill } from "../kit/ptyMain";
import type { Session } from "../kit/pty";
import type { TempData } from "../kit/tempData";

const temp = tempDirs();
const TOKEN = "pty-terminal-token";
const apis: FakeApi[] = [];
const api0 = (): FakeApi => {
  const a = FakeApi.start();
  apis.push(a);
  return a;
};
const stopApis = (): void => {
  for (const a of apis.splice(0)) {
    a.stop();
  }
};
const guarded = (body: () => Promise<void>) => async (): Promise<void> => {
  try {
    await body();
  } finally {
    stopApis();
  }
};
const done = async (s: Session): Promise<void> => {
  await quit(s);
  expect(await s.waitExit()).toBe(0);
};
const withStore = <T>(data: TempData, read: (s: Store) => T): T => {
  const opened = Store.open(data.dbPath());
  if (!opened.ok) {
    throw new Error("the database opens");
  }
  try {
    return read(opened.data);
  } finally {
    opened.data.close();
  }
};
const listed = (dir: string, drop: string[] = []): string[] =>
  readdirSync(dir).filter((n) => !n.endsWith("-wal") && !n.endsWith("-shm") && !n.endsWith(".sh") && !drop.includes(n)).sort();

export function editorScript(data: TempData, name: string, key: string, value: string): string {
  const path = join(data.path, `${name}.sh`);
  writeFileSync(path, `#!/bin/sh\nawk '{ if ($0 ~ /^${key} = /) { print "${key} = \\"${value}\\""; done = 1 } else { if ($0 ~ /^\\[/ && !done) { print "${key} = \\"${value}\\""; done = 1 } print } }' "$1" > "$1.new" && cat "$1.new" > "$1" && rm "$1.new"\n`);
  chmodSync(path, 0o755);
  return path;
}

test("typing while an upload is in flight does not create a conflict copy", guarded(async () => {
  const api = api0();
  const created = "2026-09-14T09:00:00.000Z";
  api.seed({ id: "nyc-note", title: "places in nyc to visit", content: "Original list", isPinned: false, isDeleted: false, createdAt: created, updatedAt: created });
  const data = temp();
  const s = start(data, 100, 30, { RAVEN_TEST_API_URL: api.url() });
  await s.waitForText("places in nyc");
  s.send(keys.ENTER);
  await s.waitForText("Original list");
  api.hold();
  s.send("GA first");
  await api.waitFor("the first push", (a) => a.pushes().length === 1);
  expect(JSON.stringify(api.pushes()[0])).toContain("first");
  const sockets = internetSockets(s.pid());
  expect(sockets.length).toBeGreaterThan(0);
  expect(sockets.every(isLoopbackSocket)).toBe(true);
  expect(sockets.some((n) => n.endsWith(`->127.0.0.1:${new URL(api.url()).port}`))).toBe(true);
  s.send(" second");
  await until("the second burst to be saved", () => storedContent(data, "nyc-note").includes("first second"));
  api.release();
  await api.waitFor("the first push to be applied", (a) => {
    const n = a.note("nyc-note");
    return n !== null && noteContent(n).includes("first");
  });
  s.send(" third");
  await api.waitFor("the last text on the server", (a) => {
    const n = a.note("nyc-note");
    return n !== null && noteContent(n).includes("first second third");
  });
  expect(api.pushes().length).toBeGreaterThanOrEqual(2);
  expect(api.notes().map(noteTitle)).toEqual(["places in nyc to visit"]);
  await until("the cursor to catch up", () => withStore(data, (st) => st.syncState(REVISION_CURSOR)) === String(api.revision()));
  await until("nothing left to push", () => withStore(data, (st) => {
    const r = countPending(st);
    return r.ok && r.data === 0;
  }));
  expect(notesIn(data).map((n) => n.title)).toEqual(["places in nyc to visit"]);
  const screen = s.screen();
  expect(screen).not.toContain("conflict copy");
  expect(screen).toContain("first second third");
  await done(s);
}), 60_000);

test("a rejected token is fixed through settings and the pill follows", guarded(async () => {
  const api = api0();
  api.requireToken(TOKEN);
  const data = temp();
  const editor = editorScript(data, "editor", "api_token", TOKEN);
  const stats = join(data.path, "stats.json");
  const s = start(data, 100, 30, { RAVEN_TEST_API_URL: api.url(), EDITOR: editor, VISUAL: "", RAVEN_TUI_STATS_FILE: stats });
  await waitForPill(s, "api token rejected · check settings");
  await ex(s, "settings");
  await waitForPill(s, "synced");
  expect(s.modes().alternateScreen).toBe(true);
  const path = join(data.path, "settings.toml");
  const toml = readFileSync(path, "utf8");
  expect(toml).toContain(`api_token = "${TOKEN}"`);
  expect(toml).toContain("# refine (Shift+R)");
  expect(mode(path)).toBe(0o600);
  expect(listed(data.path, ["stats.json"])).toEqual(["blobs", "locks", "logs", "raven.db", "settings.toml"]);
  s.send(keys.NEW);
  await s.waitForText("new note (1)");
  s.send("from the terminal");
  await api.waitFor("the note on the server", (a) => a.notes().some((n) => noteContent(n) === "from the terminal"));
  const pushes = api.apiCalls().filter((c) => c.path() === "/api/sync/push");
  expect(pushes.length > 0 && pushes.every((c) => c.authorization === `Bearer ${TOKEN}`)).toBe(true);
  expect(internetSockets(s.pid()).every(isLoopbackSocket)).toBe(true);
  expect(s.rawText()).not.toContain(TOKEN);
  await done(s);
  const parsed: unknown = JSON.parse(readFileSync(stats, "utf8"));
  const reload = typeof parsed === "object" && parsed !== null && "reloadMs" in parsed ? parsed.reloadMs : null;
  expect(typeof reload).toBe("number");
  expect(typeof reload === "number" && reload <= 20).toBe(true);
}), 60_000);

test("an unreachable server keeps the note here and sync now uploads it later", guarded(async () => {
  const api = api0();
  api.setDown(true);
  const data = temp();
  const s = start(data, 100, 30, { RAVEN_TEST_API_URL: api.url() });
  await waitForPill(s, "can't reach server — on tailscale?");
  s.send(keys.NEW);
  await s.waitForText("new note (1)");
  s.send("written offline");
  await until("the note to be saved", () => notesIn(data).some((n) => n.content === "written offline"));
  expect(api.notes().length).toBe(0);
  api.setDown(false);
  await ex(s, "sync");
  await api.waitFor("the note on the server", (a) => a.notes().some((n) => noteContent(n) === "written offline"));
  await waitForPill(s, "synced");
  await done(s);
}), 60_000);

test("without a pinned server a guarded run sends nothing at all", async () => {
  const s = start(temp(), 100, 30);
  await waitForPill(s, "saved locally · retry sync");
  await ex(s, "sync");
  await s.waitForText("NORMAL");
  await waitForPill(s, "saved locally · retry sync");
  expect(internetSockets(s.pid())).toEqual([]);
  await done(s);
}, 30_000);

test("a dev run uses none of what a normal run saved and saves nothing a normal run reads", guarded(async () => {
  const real = api0();
  real.requireToken(TOKEN);
  const dev = api0();
  const data = temp();
  const normal = join(data.path, "settings.toml");
  const must = (r: { ok: boolean }): void => {
    expect(r.ok).toBe(true);
  };
  must(setSetting(normal, "server_url", real.url()));
  must(setSetting(normal, "api_token", TOKEN));
  mkdirSync(join(data.path, "dev"), { recursive: true });
  must(setSetting(join(data.path, "dev", "settings.toml"), "server_url", dev.url()));
  const other = api0();
  const editor = editorScript(data, "editor", "server_url", other.url());
  let s = start(data, 100, 30, { IS_DEV: "true", EDITOR: editor });
  await waitForPill(s, "synced");
  s.send(keys.NEW);
  await s.waitForText("new note (1)");
  s.send("a dev note");
  await dev.waitFor("the dev note on the dev server", (a) => a.notes().some((n) => noteContent(n) === "a dev note"));
  expect(real.calls().length).toBe(0);
  expect(dev.calls().every((c) => c.authorization === null)).toBe(true);
  await ex(s, "settings");
  await other.waitFor("a sync with the server the dev settings now name", (a) => a.apiCalls().some((c) => c.path() === "/api/sync/pull"));
  await done(s);
  const server = (path: string): string => {
    const r = parseSettings(readFileSync(join(data.path, path), "utf8"));
    return r.ok ? r.data.settings.serverUrl : "";
  };
  expect(server("dev/settings.toml")).toBe(other.url());
  expect(server("settings.toml")).toBe(real.url());
  expect(real.calls().length).toBe(0);
  s = start(data, 100, 30);
  await waitForPill(s, "synced");
  expect(await s.waitForText("no notes yet")).not.toContain("new note (1)");
  const calls = real.apiCalls();
  expect(calls.length > 0 && calls.every((c) => c.authorization === `Bearer ${TOKEN}`)).toBe(true);
  expect(real.notes().length).toBe(0);
  expect(internetSockets(s.pid()).every(isLoopbackSocket)).toBe(true);
  await done(s);
  expect(listed(data.path)).toEqual(["blobs", "dev", "locks", "logs", "raven.db", "settings.toml"]);
  expect(listed(join(data.path, "dev"))).toEqual(["blobs", "locks", "logs", "raven.db", "settings.toml", "state.json", "undo"]);
}), 60_000);
