import { expect, test } from "bun:test";
import { EDITABLE, READ_ONLY } from "../../src/app/notelock";
import { FakeApi } from "../kit/fakeApi";
import type { Session } from "../kit/pty";
import { back as backKey, keys, notesIn, pill, quit, seedIds, start, storedContent, tempDirs, until } from "../kit/ptyMain";
import type { TempData } from "../kit/tempData";

const temp = tempDirs();
const nap = (ms: number): Promise<void> => Bun.sleep(ms);
const firstRow = (screen: string): string => (screen.split("\n")[5] ?? "").trim();
const seed = (data: TempData): [string, string] => {
  const [x, y] = seedIds(data, [["xray", "x body"], ["yankee", "y body"]]);
  return [x ?? "", y ?? ""];
};

const open = async (s: Session, title: string): Promise<void> => {
  s.send(`/${title}`);
  await s.waitForText("1 of");
  s.send(keys.ENTER);
  await nap(80);
  s.send(keys.ENTER);
  await s.waitFor(`${title} in the editor`, (x) => (x.split("\n")[0] ?? "").includes(title) && x.includes("ln 1"));
};

const back = async (s: Session): Promise<void> => {
  await backKey(s);
  await s.waitFor("the list", (x) => x.startsWith(" raven"));
  await nap(80);
  s.send(keys.ESC);
  await nap(80);
};

test("two apps share a data dir and a note is one app's to edit", async () => {
  const data = temp();
  const [x, y] = seed(data);
  const a = start(data, 100, 30);
  const b = start(data, 100, 30);
  await a.waitForText("2 notes");
  await b.waitForText("2 notes");
  await open(a, "xray");
  a.send("A from a");
  await a.waitForText("x body from a");
  await until("A's text saved", () => storedContent(data, x) === "x body from a");
  await open(b, "xray");
  await b.waitForText(READ_ONLY);
  await b.waitFor("B shows what A saved", (t) => firstRow(t) === "x body from a");
  b.send("A nope");
  await nap(80);
  b.send(keys.ESC);
  await nap(300);
  expect(firstRow(b.screen())).toBe("x body from a");
  expect(b.screen()).not.toContain("INSERT");
  b.send("dd");
  await nap(300);
  expect(firstRow(b.screen())).toBe("x body from a");
  expect(storedContent(data, x)).toBe("x body from a");
  a.send(" and more");
  await until("A's second save", () => storedContent(data, x) === "x body from a and more");
  await b.waitFor("B follows A's save", (t) => firstRow(t) === "x body from a and more");
  await back(b);
  await open(b, "yankee");
  expect(b.screen()).not.toContain(READ_ONLY);
  b.send("A from b");
  await b.waitForText("y body from b");
  await until("B's text saved", () => storedContent(data, y) === "y body from b");
  await nap(80);
  b.send(keys.ESC);
  await back(a);
  await open(a, "yankee");
  await a.waitForText(READ_ONLY);
  await a.waitFor("A shows what B saved", (t) => firstRow(t) === "y body from b");
  await back(a);
  await back(b);
  await open(b, "xray");
  await nap(300);
  expect(b.screen()).not.toContain(READ_ONLY);
  await back(b);
  await open(a, "xray");
  await open(b, "xray");
  await b.waitForText(READ_ONLY);
  await quit(a);
  expect(await a.waitExit()).toBe(0);
  await b.waitForText(EDITABLE);
  b.send("A by b");
  await until("B's edit of xray saved", () => storedContent(data, x) === "x body from a and more by b");
  await nap(80);
  b.send(keys.ESC);
  await back(b);
  const c = start(data, 100, 30);
  await c.waitForText("2 notes");
  await open(c, "xray");
  await open(b, "xray");
  await b.waitForText(READ_ONLY);
  c.signal("SIGKILL");
  await c.waitExit();
  await b.waitForText(EDITABLE);
  b.send("A!");
  await until("B's edit after the kill saved", () => storedContent(data, x) === "x body from a and more by b!");
  await nap(80);
  b.send(keys.ESC);
  await quit(b);
  expect(await b.waitExit()).toBe(0);
}, 120_000);

test("only one app syncs and the other's writes still reach the server", async () => {
  const api = FakeApi.start();
  try {
    const data = temp();
    const [, y] = seed(data);
    const env = { RAVEN_TEST_API_URL: api.url(), RAVEN_API_TOKEN: "multi-token" };
    const a = start(data, 100, 30, env);
    await a.waitForText("2 notes");
    await a.waitFor("A synced", (t) => pill(t).startsWith("synced"));
    const b = start(data, 100, 30, env);
    await b.waitForText("2 notes");
    await b.waitFor("B shows the other app's sync", (t) => t.includes("(other raven-t") && pill(t).startsWith("synced"));
    expect(a.screen()).not.toContain("(other raven-t");
    await open(b, "yankee");
    b.send("A pushed by a");
    await until("B's text saved", () => storedContent(data, y) === "y body pushed by a");
    await until("pushed to the server", () => api.note(y)?.wire.content === "y body pushed by a");
    expect(api.calls().filter((c) => c.path() === "/api/sync/push").length).toBeGreaterThanOrEqual(1);
    expect(b.screen()).toContain("(other raven-t");
    await nap(80);
    b.send(keys.ESC);
    await quit(a);
    expect(await a.waitExit()).toBe(0);
    b.send(":sync\r");
    await b.waitFor("B syncs itself now", (t) => pill(t).startsWith("synced") && !t.includes("(other raven-t"));
    await quit(b);
    expect(await b.waitExit()).toBe(0);
  } finally {
    api.stop();
  }
}, 60_000);

test("writes from two apps at once all land", async () => {
  const data = temp();
  const [x, y] = seed(data);
  const a = start(data, 100, 30);
  const b = start(data, 100, 30);
  await a.waitForText("2 notes");
  await b.waitForText("2 notes");
  await open(a, "xray");
  await open(b, "yankee");
  a.send("A");
  b.send("A");
  let wantX = "x body";
  let wantY = "y body";
  for (let n = 0; n < 20; n++) {
    a.send(` a${n}`);
    b.send(` b${n}`);
    wantX += ` a${n}`;
    wantY += ` b${n}`;
    await nap(40);
  }
  await until("both notes saved whole", () => storedContent(data, x) === wantX && storedContent(data, y) === wantY);
  await nap(80);
  a.send(keys.ESC);
  await nap(80);
  b.send(keys.ESC);
  await back(a);
  await back(b);
  a.send(keys.NEW);
  b.send(keys.NEW);
  await until("four notes", () => notesIn(data).length === 4);
  await quit(a);
  await quit(b);
  expect(await a.waitExit()).toBe(0);
  expect(await b.waitExit()).toBe(0);
}, 60_000);
