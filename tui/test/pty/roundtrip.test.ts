import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { countPending } from "../../src/net/sync";
import { Store } from "../../src/store/repo";
import { cli } from "../kit/bin";
import { DEV_STACK_SET, DevStack, type SecondState } from "../kit/devStack";
import { ex, internetSockets, isLoopbackSocket, keys, quit, start, tempDirs, waitForPill } from "../kit/ptyMain";

const temp = tempDirs();

const secondSees = async <T>(what: string, sync: () => SecondState, found: (s: SecondState) => T | null): Promise<T> => {
  const deadline = Date.now() + 30_000;
  for (;;) {
    const state = sync();
    const value = found(state);
    if (value !== null) {
      return value;
    }
    if (Date.now() > deadline) {
      throw new Error(`the second device never saw ${what}: ${JSON.stringify(state)}`);
    }
    await Bun.sleep(200);
  }
};

test.if(DEV_STACK_SET)("a note typed in the terminal reaches the server and a second device and comes back", async () => {
  const stack = new DevStack();
  const second = stack.secondDevice();
  const data = temp();
  const s = start(data, 100, 30, { RAVEN_TEST_API_URL: stack.url, EDITOR: "true" });
  await s.waitFor("the list page", (t) => t.includes("[notes]"));
  await waitForPill(s, "api token rejected");
  const out = await cli(data.path, ["settings", "set", "api_token", "-"], { RAVEN_USER_DATA_DIR: data.path }, `${stack.token}\n`);
  expect(out.code).toBe(0);
  expect(out.stdout).not.toContain(stack.token);
  expect(readFileSync(join(data.path, "settings.toml"), "utf8")).toContain(`api_token = "${stack.token}"`);
  await ex(s, "settings");
  await waitForPill(s, "synced");
  const marker = `typed in the terminal ${process.pid}`;
  s.send(keys.NEW);
  await s.waitFor("a new note to open", (t) => t.includes("new note ("));
  s.send(marker);
  await s.waitForText(marker);
  const id = await secondSees("the terminal's note", () => second.sync(), (st) => st.notes.find((n) => n.content === marker)?.id ?? null);
  expect(internetSockets(s.pid()).every(isLoopbackSocket)).toBe(true);
  const back = `${marker} — and back from the second device`;
  const state = second.run([{ op: "update", id, content: back }, { op: "sync" }]);
  expect(state.pending).toBe(0);
  await ex(s, "sync");
  await s.waitForText("and back from the second device");
  const opened = Store.open(data.dbPath());
  if (!opened.ok) {
    throw new Error("the database opens");
  }
  expect(opened.data.getNote(id)?.content).toBe(back);
  const pending = countPending(opened.data);
  expect(pending.ok ? pending.data : -1).toBe(0);
  expect(opened.data.listNotes().filter((n) => n.content.includes(marker)).map((n) => n.id)).toEqual([id]);
  opened.data.close();
  const after = second.sync();
  expect(after.notes.find((n) => n.id === id)?.content).toBe(back);
  expect(after.notes.filter((n) => n.content.includes(marker)).length).toBe(1);
  expect(s.rawText()).not.toContain(stack.token);
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 120_000);
