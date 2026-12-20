import { expect, test } from "bun:test";
import { existsSync, mkdirSync, readdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { KILL_AT_ENV } from "../../src/cli/settingsCli";
import { lockExisting } from "../../src/store/locks";
import { mode } from "../../src/store/fsx";
import { STEPS } from "../../src/store/migrate";
import { TEMPLATE } from "../../src/store/settings";
import { cli } from "../kit/bin";
import { FakeApi } from "../kit/fakeApi";
import { noteContent } from "../kit/fakeApi";
import * as legacy from "../kit/legacy";
import { internetSockets, isLoopbackSocket, keys, quit, start, tempDirs, waitForPill } from "../kit/ptyMain";
import type { TempData } from "../kit/tempData";

const temp = tempDirs();
const TOKEN = "pty-settings-token";

const filesHolding = (dir: string, needle: string): string[] =>
  [...legacy.snapshot(dir).entries()].filter(([, b64]) => Buffer.from(b64, "base64").includes(needle)).map(([name]) => name);

const withApi = async (body: (api: FakeApi) => Promise<void>): Promise<void> => {
  const api = FakeApi.start();
  try {
    await body(api);
  } finally {
    api.stop();
  }
};

test("a fresh home gets ~/.raven owner-only with the commented template", async () => {
  const data = temp();
  const home = join(data.path, "home");
  mkdirSync(home, { recursive: true });
  const out = await cli(home, ["settings", "path"]);
  expect(out.code).toBe(0);
  const path = join(home, ".raven", "settings.toml");
  expect(out.stdout.trim()).toBe(path);
  expect(mode(join(home, ".raven"))).toBe(0o700);
  expect(mode(path)).toBe(0o600);
  expect(readFileSync(path, "utf8")).toBe(TEMPLATE);
  const s = start(data, 100, 30, { HOME: home, RAVEN_USER_DATA_DIR: "", RAVEN_TUI_LEGACY_DIR: join(home, "no-v1-folder") });
  await s.waitForText("no notes yet");
  await quit(s);
  expect(await s.waitExit()).toBe(0);
  const raven = join(home, ".raven");
  for (const file of ["raven.db", "settings.toml"]) {
    expect(mode(join(raven, file))).toBe(0o600);
  }
  expect(mode(join(raven, "blobs"))).toBe(0o700);
  expect(existsSync(join(data.path, "raven.db"))).toBe(false);
}, 30_000);

test("settings set reads a secret from stdin and sync uses it", async () => {
  await withApi(async (api) => {
    const data = temp();
    api.requireToken(TOKEN);
    let out = await cli(data.path, ["settings", "set", "api_token", "-"], { RAVEN_USER_DATA_DIR: data.path }, `${TOKEN}\n`);
    expect(out.code).toBe(0);
    expect(out.stdout.startsWith("api_token = (hidden)")).toBe(true);
    expect(out.stdout).not.toContain(TOKEN);
    expect(readFileSync(join(data.path, "settings.toml"), "utf8")).toBe(TEMPLATE.replace('openai_api_key = ""        # refine (Shift+R)\n', `openai_api_key = ""        # refine (Shift+R)\napi_token = "${TOKEN}"\n`));
    expect(mode(join(data.path, "settings.toml"))).toBe(0o600);
    out = await cli(data.path, ["settings", "set", "refine.effort", "max"], { RAVEN_USER_DATA_DIR: data.path });
    expect(out.code).not.toBe(0);
    expect(out.stderr).toContain("refine.effort: expected one of");
    const s = start(data, 100, 30, { RAVEN_TEST_API_URL: api.url() });
    await waitForPill(s, "synced");
    s.send(keys.NEW);
    await s.waitForText("new note (1)");
    s.send("token from stdin");
    await api.waitFor("the note on the server", (a) => a.notes().some((n) => noteContent(n) === "token from stdin"));
    const calls = api.apiCalls();
    expect(calls.length > 0 && calls.every((c) => c.authorization === `Bearer ${TOKEN}`)).toBe(true);
    expect(s.rawText()).not.toContain(TOKEN);
    expect(internetSockets(s.pid()).every(isLoopbackSocket)).toBe(true);
    await quit(s);
    expect(await s.waitExit()).toBe(0);
    out = await cli(data.path, ["settings", "check"], { RAVEN_USER_DATA_DIR: data.path, RAVEN_TEST_API_URL: api.url() });
    expect(out.code).toBe(0);
    expect(out.stdout).toContain("connected.");
    expect(out.stdout).toContain("no openai_api_key yet");
    expect(out.stdout).not.toContain(TOKEN);
  });
}, 30_000);

const v1Home = (data: TempData): [string, string, Map<string, string>] => {
  const home = join(data.path, "home");
  const old = join(home, "Library", "Application Support", "com.twozero.tui");
  legacy.build(old);
  return [home, old, legacy.snapshot(old)];
};

const assertMoved = (home: string, old: string, before: Map<string, string>): void => {
  expect(existsSync(old)).toBe(false);
  const kept = readdirSync(dirname(old)).filter((n) => n.includes("com.twozero.tui.migrated-")).map((n) => join(dirname(old), n));
  expect(kept.length).toBe(1);
  const keptDir = kept[0] ?? "";
  expect(legacy.snapshot(keptDir)).toEqual(before);
  const db = join(home, ".raven", "raven.db");
  for (const table of ["notes", "files", "sync_state"]) {
    expect(legacy.rows(db, table)).toEqual(legacy.rows(join(keptDir, "twozero.db"), table));
  }
  expect(legacy.rows(db, "notes").length).toBe(15);
  const toml = readFileSync(join(home, ".raven", "settings.toml"), "utf8");
  expect(toml.includes(legacy.TOKEN) && toml.includes(legacy.SERVER)).toBe(true);
  expect(filesHolding(join(home, ".raven"), legacy.ANTHROPIC_KEY)).toEqual([]);
};

test("a SIGKILL at every step of the move leaves the v1 folder intact and the next start completes", async () => {
  for (const step of STEPS) {
    const data = temp();
    const [home, old, before] = v1Home(data);
    let out = await cli(home, ["settings", "path"], { RAVEN_TUI_LEGACY_DIR: old, [KILL_AT_ENV]: step });
    expect(out.signal).toBe("SIGKILL");
    expect(legacy.snapshot(old)).toEqual(before);
    if (step !== "committed") {
      expect(existsSync(join(home, ".raven"))).toBe(false);
    }
    out = await cli(home, ["settings", "path"], { RAVEN_TUI_LEGACY_DIR: old });
    expect(out.code).toBe(0);
    expect(out.stderr).toContain("the old folder is kept as");
    assertMoved(home, old, before);
  }
}, 60_000);

test("the app starts on the moved notes and says where the old folder went", async () => {
  const data = temp();
  const [home, old, before] = v1Home(data);
  const s = start(data, 120, 40, { HOME: home, RAVEN_USER_DATA_DIR: "", RAVEN_TUI_LEGACY_DIR: old, RAVEN_TEST_API_URL: legacy.SERVER });
  const screen = await s.waitForText("new note (15)");
  expect(screen).toContain("15 notes");
  expect(screen).toContain("moved raven-tui");
  await quit(s);
  expect(await s.waitExit()).toBe(0);
  assertMoved(home, old, before);
}, 30_000);

test("a v1 app still running refuses the move and changes nothing", async () => {
  const data = temp();
  const [home, old, before] = v1Home(data);
  const held = lockExisting(join(old, "lock"));
  expect(held.ok && held.data !== null && held.data !== "missing").toBe(true);
  try {
    const out = await cli(home, ["settings", "path"], { RAVEN_TUI_LEGACY_DIR: old });
    expect(out.code).not.toBe(0);
    expect(out.stderr).toContain("raven-tui is still running from the old folder");
    expect(legacy.snapshot(old)).toEqual(before);
    expect(existsSync(join(home, ".raven"))).toBe(false);
  } finally {
    if (held.ok && held.data !== null && held.data !== "missing") {
      held.data.release();
    }
  }
}, 30_000);

test("a dev run touches only dev/ and environment secrets reach no file", async () => {
  await withApi(async (api) => {
    const data = temp();
    const secrets: [string, string][] = [["RAVEN_API_TOKEN", "env-token-never-written"], ["OPENAI_API_KEY", "sk-env-never-written"]];
    const s = start(data, 100, 30, { IS_DEV: "true", RAVEN_TEST_API_URL: api.url(), ...Object.fromEntries(secrets) });
    await waitForPill(s, "synced");
    s.send(keys.NEW);
    await s.waitForText("new note (1)");
    s.send("dev only");
    await api.waitFor("the dev note", (a) => a.notes().some((n) => noteContent(n) === "dev only"));
    await quit(s);
    expect(await s.waitExit()).toBe(0);
    expect(readdirSync(data.path).sort()).toEqual(["dev"]);
    expect(existsSync(join(data.path, "dev", "raven.db")) && existsSync(join(data.path, "dev", "settings.toml"))).toBe(true);
    for (const [, value] of secrets) {
      expect(filesHolding(data.path, value)).toEqual([]);
    }
    expect(api.apiCalls().every((c) => c.authorization === "Bearer env-token-never-written")).toBe(true);
  });
}, 30_000);

test("a dev run with the v1 folder present never moves it and writes only dev/", async () => {
  await withApi(async (api) => {
    const data = temp();
    const [home, old, before] = v1Home(data);
    let out = await cli(home, ["settings", "path"], { RAVEN_TUI_LEGACY_DIR: old, IS_DEV: "true", RAVEN_TEST_API_URL: api.url() });
    expect(out.code).toBe(0);
    expect(out.stdout.trim()).toBe(join(home, ".raven", "dev", "settings.toml"));
    const s = start(data, 100, 30, { HOME: home, RAVEN_USER_DATA_DIR: "", RAVEN_TUI_LEGACY_DIR: old, IS_DEV: "true", RAVEN_TEST_API_URL: api.url() });
    await s.waitForText("no notes yet");
    s.send(keys.NEW);
    await s.waitForText("new note (1)");
    s.send("a dev note");
    await api.waitFor("the dev note", (a) => a.notes().some((n) => noteContent(n) === "a dev note"));
    expect(s.screen()).not.toContain("moved raven-tui");
    await quit(s);
    expect(await s.waitExit()).toBe(0);
    expect(legacy.snapshot(old)).toEqual(before);
    expect(readdirSync(join(home, ".raven")).sort()).toEqual(["dev"]);
    expect(existsSync(join(home, ".raven", "dev", "raven.db"))).toBe(true);
    out = await cli(home, ["settings", "path"], { RAVEN_TUI_LEGACY_DIR: old });
    expect(out.code === 0 && out.stderr.includes("the old folder is kept as")).toBe(true);
    assertMoved(home, old, before);
  });
}, 30_000);
