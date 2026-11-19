import { afterEach, expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { LOCAL_API_URL, PROD_API_URL } from "../../src/net/server";
import { Store } from "../../src/store/repo";
import { runBinary, type Output } from "../kit/bin";
import { FakeApi } from "../kit/fakeApi";

const apis: FakeApi[] = [];
afterEach(() => {
  for (const a of apis.splice(0)) {
    a.stop();
  }
});

const temp = (): string => mkdtempSync(join(tmpdir(), "raven-self-"));

function selfTest(dir: string, env: Record<string, string> = {}): Promise<Output> {
  return runBinary(["--self-test"], { RAVEN_HEADLESS: "1", RAVEN_USER_DATA_DIR: dir, RAVEN_TUI_LOOPBACK_ONLY: "1", ...env });
}

test("the self-test passes on an empty data dir and leaves it clean", async () => {
  const dir = temp();
  const api = FakeApi.start();
  apis.push(api);
  const out = await selfTest(dir, { RAVEN_TEST_API_URL: api.url() });
  expect(out.code).toBe(0);
  expect(out.stdout.endsWith("self-test passed\n")).toBe(true);
  for (const check of ["data dir", "store", "blobs", "settings", "api token", "server", "network guard"]) {
    const line = out.stdout.split("\n").find((l) => l.includes(check)) ?? "";
    expect(line.trimStart().startsWith("ok")).toBe(true);
  }
  expect(out.stdout).toContain(`${api.url()} \u00b7 pinned by RAVEN_TEST_API_URL \u00b7 connected \u2014 the server answered without an api token.`);
  expect(out.stdout).toContain("api token      none in settings.toml");
  expect(api.calls().map((c) => c.path())).toEqual(["/health", "/api/sync/pull"]);
  expect(out.stdout).not.toContain("\x1b");
  expect(readdirSync(dir).filter((n) => n.includes("self-test"))).toEqual([]);
  const db = join(dir, "raven.db");
  if (existsSync(db)) {
    const store = Store.open(db);
    expect(store.ok && store.data.listNotes().length === 0).toBe(true);
  }
});

test("the self-test names the server it would use without contacting it", async () => {
  const dir = temp();
  writeFileSync(join(dir, "settings.toml"), 'server_url = "https://notes.example.invalid"\n');
  const out = await selfTest(dir, { RAVEN_API_TOKEN: "sekret-from-env" });
  expect(out.code).toBe(0);
  expect(out.stdout).toContain("https://notes.example.invalid \u00b7 not contacted");
  expect(out.stdout).toContain("from RAVEN_API_TOKEN, never written");
  expect(out.stdout.includes("sekret-from-env") || out.stderr.includes("sekret-from-env")).toBe(false);
  expect(readFileSync(join(dir, "settings.toml"), "utf8")).not.toContain("sekret-from-env");
});

test("the self-test reports a rejected token on the pinned server", async () => {
  const dir = temp();
  const api = FakeApi.start();
  apis.push(api);
  api.requireToken("right");
  const out = await selfTest(dir, { RAVEN_TEST_API_URL: api.url(), RAVEN_API_TOKEN: "wrong" });
  expect(out.code).toBe(1);
  expect(out.stdout).toContain("the server rejected this api token.");
  expect(out.stdout.endsWith("self-test FAILED\n")).toBe(true);
});

test("the self-test fails loudly when the data dir cannot be used", async () => {
  const dir = temp();
  const file = join(dir, "not-a-directory");
  writeFileSync(file, "x");
  const out = await selfTest(file);
  expect(out.code).toBe(1);
  expect(out.stdout.includes("FAIL") && out.stdout.endsWith("self-test FAILED\n")).toBe(true);
});

test("a dev run names its own settings and token and never the production server", async () => {
  const dir = temp();
  const write = (name: string, text: string): void => {
    const path = join(dir, name);
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, text);
  };
  write("settings.toml", `server_url = "${PROD_API_URL}"\napi_token = "the-real-token"\n`);
  const run = async (env: Record<string, string>): Promise<string> => {
    const out = await selfTest(dir, env);
    expect(out.code).toBe(0);
    expect(out.stdout).not.toContain("the-real-token");
    return out.stdout;
  };
  const normal = await run({});
  expect(normal).toContain(`${PROD_API_URL} \u00b7 not contacted`);
  expect(normal).toContain("api_token in settings.toml");
  const dev = await run({ IS_DEV: "true" });
  expect(dev).toContain(`${LOCAL_API_URL} \u00b7 not contacted`);
  expect(dev.includes("none in settings.toml") && dev.includes("/dev/settings.toml")).toBe(true);
  expect(dev.includes("/dev/raven.db") && dev.includes("/dev/blobs")).toBe(true);
  expect(dev).not.toContain(PROD_API_URL);
  write("dev/settings.toml", `server_url = "${PROD_API_URL}/"\n`);
  const envs: Record<string, string>[] = [{ IS_DEV: "true" }, { IS_DEV: "true", RAVEN_API_URL: PROD_API_URL }];
  for (const env of envs) {
    const d = await run(env);
    expect(d).toContain(`${LOCAL_API_URL} \u00b7 not contacted`);
    expect(d).not.toContain(`${PROD_API_URL} \u00b7`);
  }
  write("dev/settings.toml", 'server_url = "https://dev.example.invalid"\napi_token = "the-dev-token"\n');
  const dev2 = await run({ IS_DEV: "true" });
  expect(dev2).toContain("https://dev.example.invalid \u00b7 not contacted");
  expect(dev2.includes("api_token in settings.toml") && !dev2.includes("the-dev-token")).toBe(true);
  const normal2 = await run({});
  expect(normal2).toContain(`${PROD_API_URL} \u00b7 not contacted`);
  expect(normal2.includes("dev.example.invalid") || normal2.includes("/dev/")).toBe(false);
});
