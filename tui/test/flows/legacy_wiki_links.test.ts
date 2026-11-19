import { afterEach, expect, test } from "bun:test";
import { chord, ex, key, open, text, titles, typeText, vim } from "../kit/drive";
import { FakeApi } from "../kit/fakeApi";
import { blocked, connect, Harness, net } from "../kit/harness";
import { cellOf, count, styleAt } from "../kit/look";
import { RESET, rgbOf } from "../../src/view/buffer";

const NOTES: [string, string, string][] = [["legacy-a", "Alpha", "Alpha\n\nOriginal body"], ["legacy-b", "Beta", "Beta"], ["legacy-c", "Gamma", "Gamma"]];
const apis: FakeApi[] = [];
afterEach(() => apis.splice(0).forEach((a) => a.stop()));

function contents(h: Harness): [string, string][] {
  return h.store.listNotes().map((n): [string, string] => [n.title, n.content]).sort((a, b) => (a[0] < b[0] ? -1 : 1));
}

const expected = (): [string, string][] => NOTES.map(([, t, c]) => [t, c]);

function luminance(color: number): number {
  const ch = (v: number): number => {
    const x = v / 255;
    return x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4;
  };
  const [r, g, b] = rgbOf(color);
  return 0.2126 * ch(r) + 0.7152 * ch(g) + 0.0722 * ch(b);
}

async function keptAndDark(h0: Harness, api: FakeApi): Promise<void> {
  expect(contents(h0)).toEqual(expected());
  open(h0, "Alpha");
  chord(h0, "end", { ctrl: true });
  open(h0, "Beta");
  expect(text(h0)).toBe("Beta");
  open(h0, "Alpha");
  expect(text(h0)).toBe("Alpha\n\nOriginal body");
  const h = h0.relaunch();
  connect(h, { testApiUrl: api.url() });
  await net(h);
  expect(contents(h)).toEqual(expected());
  open(h, "Alpha");
  vim(h, "Go");
  typeText(h, "[[");
  const popup = h.app.note?.completion ?? null;
  const labels = popup === null ? [] : popup.labels();
  expect(labels.pop()).toBe("create new note");
  expect(labels.sort()).toEqual(["Alpha", "Beta", "Gamma"]);
  const [x, y] = cellOf(h, "create new note");
  const panel = styleAt(h, x, y);
  const chosen = styleAt(h, x, y - 3);
  expect(styleAt(h, x, y - 1).bg).toBe(panel.bg);
  expect(panel.bg).toBe(RESET);
  expect((luminance(panel.fg) + 0.05) / (luminance(0x1e1e1e) + 0.05)).toBeGreaterThan(4.5);
  expect(chosen.bg).not.toBe(panel.bg);
  key(h, "esc");
  expect(h.app.note?.completion).toBeNull();
  expect(count(h, "create new note")).toBe(0);
  expect(blocked(h)).toEqual([]);
  expect(api.calls().every((c) => !c.path().includes("/api/links"))).toBe(true);
}

test("preserves note text with related items from local and uses a dark completion menu", async () => {
  const api = FakeApi.start();
  apis.push(api);
  const h = Harness.withNotes(120, 40, NOTES.map(([, t, c]) => [t, c]));
  connect(h, { testApiUrl: api.url() });
  await net(h);
  await keptAndDark(h, api);
});

test("preserves note text with related items from delayed sync and uses a dark completion menu", async () => {
  const api = FakeApi.start();
  apis.push(api);
  const h = Harness.withNotes(120, 40);
  connect(h, { testApiUrl: api.url() });
  await net(h);
  expect(titles(h)).toEqual([]);
  for (const [id, title, content] of NOTES) {
    const at = "2026-09-14T09:00:00.000Z";
    api.seed({ id, title, content, isPinned: false, isDeleted: false, createdAt: at, updatedAt: at });
  }
  ex(h, "sync");
  await net(h);
  await keptAndDark(h, api);
});
