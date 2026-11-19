import { expect, test } from "bun:test";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { mode } from "../../src/store/fsx";
import { cli } from "../kit/bin";
import { FakeOpenAi } from "../kit/fakeOpenai";
import type { Session } from "../kit/pty";
import { internetSockets, isLoopbackSocket, keys, quit, start, tempDirs } from "../kit/ptyMain";
import type { TempData } from "../kit/tempData";

const temp = tempDirs();
const KEY = "sk-proj-pty-secret-0123456789";
const ROUGH_1 = "met w/ sam abt the roadmap - need too ship sync first";
const ROUGH_2 = "todo ask jess abt settings";
const REFINED = "## Roadmap meeting with Sam\n\n- We need to ship **sync** first.\n\n## To do\n\n- [ ] Ask Jess about settings.\n";
const NO_KEY = "add openai_api_key to ~/.raven/settings.toml (:settings).";

export async function startWithNote(data: TempData, env: Record<string, string>, lines: [string, string]): Promise<Session> {
  const s = start(data, 110, 32, env);
  await s.waitForText("no notes yet");
  s.send(keys.NEW);
  await s.waitForText("new note (1)");
  s.send(lines[0]);
  s.send(keys.ENTER);
  s.send(lines[1]);
  await s.waitForText(lines[1]);
  await Bun.sleep(80);
  s.send(keys.ESC);
  await s.waitForText("NORMAL");
  return s;
}

const done = async (s: Session): Promise<void> => {
  await quit(s);
  expect(await s.waitExit()).toBe(0);
};

test("a key set from stdin refines a note and revert puts it back", async () => {
  const openai = FakeOpenAi.start();
  try {
    openai.reply(REFINED);
    const url = openai.url();
    const data = temp();
    let s = await startWithNote(data, { RAVEN_TEST_OPENAI_URL: url }, [ROUGH_1, ROUGH_2]);
    s.send("R");
    await s.waitForText(NO_KEY);
    s.send(keys.ESC);
    await s.waitFor("the bar to close", (t) => !t.includes(NO_KEY));
    await done(s);
    expect(openai.calls()).toEqual([]);
    let out = await cli(data.path, ["settings", "set", "openai_api_key", "-"], { RAVEN_USER_DATA_DIR: data.path }, `${KEY}\n`);
    expect(out.code).toBe(0);
    expect(out.stdout).not.toContain(KEY);
    const settings = join(data.path, "settings.toml");
    expect(mode(settings)).toBe(0o600);
    expect(readFileSync(settings, "utf8")).toContain(`openai_api_key = "${KEY}"`);
    out = await cli(data.path, ["settings", "check"], { RAVEN_USER_DATA_DIR: data.path, RAVEN_TEST_OPENAI_URL: url, RAVEN_TEST_API_URL: "http://127.0.0.1:9" });
    expect(out.stdout).toContain("ok    openai    gpt-6-luna · the key works");
    expect(out.stdout).not.toContain(KEY);
    const checks = openai.checks();
    expect(checks.length).toBe(1);
    expect([checks[0]?.path, checks[0]?.apiKey()]).toEqual(["/v1/models/gpt-6-luna", KEY]);
    s = start(data, 110, 32, { RAVEN_TEST_OPENAI_URL: url });
    await s.waitForText("new note (1)");
    s.send(keys.ENTER);
    await s.waitForText(ROUGH_2);
    s.send("R");
    const screen = await s.waitFor("the refine to land", (t) => t.includes("refined") && t.includes("u revert"));
    expect(screen.includes("roadmap meeting with sam") && screen.includes("ask jess about settings.")).toBe(true);
    expect(screen).not.toContain("need too ship");
    expect(screen).toContain("$0.0009");
    const completions = openai.completions();
    expect(completions.length).toBe(1);
    const call = completions[0];
    expect(call?.apiKey()).toBe(KEY);
    expect(call?.body).toMatchObject({ model: "gpt-6-luna", store: false, reasoning: { effort: "low" } });
    expect(call?.prompt().endsWith(`${ROUGH_1}\n${ROUGH_2}`)).toBe(true);
    expect(internetSockets(s.pid()).every(isLoopbackSocket)).toBe(true);
    s.send("u");
    await s.waitFor("the revert", (t) => t.includes(ROUGH_2) && !t.includes("u revert"));
    expect(s.rawText()).not.toContain(KEY);
    await done(s);
  } finally {
    openai.stop();
  }
}, 60_000);

test("a rejected key says so", async () => {
  const openai = FakeOpenAi.start();
  try {
    openai.refuseKey(KEY);
    const url = openai.url();
    const data = temp();
    const s = await startWithNote(data, { RAVEN_TEST_OPENAI_URL: url, OPENAI_API_KEY: KEY }, [ROUGH_1, ROUGH_2]);
    s.send("R");
    expect(await s.waitForText("openai did not accept that api key.")).toContain(ROUGH_1);
    expect(s.rawText()).not.toContain(KEY);
    await done(s);
    const out = await cli(data.path, ["settings", "check"], { RAVEN_USER_DATA_DIR: data.path, RAVEN_TEST_OPENAI_URL: url, RAVEN_TEST_API_URL: "http://127.0.0.1:9", OPENAI_API_KEY: KEY });
    expect(out.code).not.toBe(0);
    expect(out.stdout).toContain("FAIL  openai    gpt-6-luna · openai did not accept that api key. (key from OPENAI_API_KEY)");
    expect(readFileSync(join(data.path, "settings.toml"), "utf8")).toContain('openai_api_key = ""');
  } finally {
    openai.stop();
  }
}, 60_000);

test("a guarded run cannot reach api.openai.com", async () => {
  const cases: Record<string, string>[] = [{ OPENAI_API_KEY: KEY }, { OPENAI_API_KEY: KEY, RAVEN_TEST_OPENAI_URL: "https://api.openai.com" }];
  for (const env of cases) {
    const data = temp();
    const s = await startWithNote(data, env, [ROUGH_1, ROUGH_2]);
    s.send("R");
    expect(await s.waitForText("could not reach openai: blocked a request to")).toContain(ROUGH_1);
    expect(internetSockets(s.pid())).toEqual([]);
    let toml = "";
    try {
      toml = readFileSync(join(data.path, "settings.toml"), "utf8");
    } catch {
      toml = "";
    }
    expect(toml).not.toContain(KEY);
    expect(existsSync(join(data.path, "anthropic-api-key"))).toBe(false);
    expect(s.rawText()).not.toContain(KEY);
    await done(s);
  }
}, 60_000);
