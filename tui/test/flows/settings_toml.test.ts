import { expect, test } from "bun:test";
import { chmodSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { findCommand } from "../../src/app/commands/registry";
import { PREVIEW_SOURCE } from "../../src/app/hnotes/state";
import { mode as fileMode } from "../../src/store/fsx";
import { parseSettings, setSetting, TEMPLATE } from "../../src/store/settings";
import { advance, ex, flat, key, newNote, pages, runCommand, screen } from "../kit/drive";
import { coloured } from "../kit/files";
import { openHnoteRow } from "../kit/hnotes";
import { PAPER, writtenPagePng } from "../kit/pages";
import { replyError } from "../kit/reply";
import { FakeApi, type Call } from "../kit/fakeApi";
import { set } from "../kit/graph";
import { blocked, connect, Harness, net, type Env } from "../kit/harness";

const TOKEN = "flows-terminal-token";
const BEARER = `Bearer ${TOKEN}`;

const calls = (api: FakeApi): Call[] => api.apiCalls();
const pulled = (api: FakeApi): boolean => calls(api).some((c) => c.path() === "/api/sync/pull");
const settingsPath = (h: Harness): string => join(h.dir, "settings.toml");
const storedToken = (h: Harness): string => {
  const r = parseSettings(readFileSync(settingsPath(h), "utf8"));
  return r.ok ? r.data.settings.apiToken.expose() : "";
};
const pill = (h: Harness): string => {
  const label = h.app.sync.enabled ? h.app.sync.label(h.now) : "";
  return label !== "" && screen(h).includes(label) ? label : "";
};
const settle = async (h: Harness): Promise<void> => {
  for (let round = 0; round < 8; round++) {
    await net(h);
    advance(h, 0);
    if (h.syncPending.length === 0) {
      return;
    }
  }
};
const live = async (h: Harness, env: Env): Promise<void> => {
  connect(h, env);
  await settle(h);
};
const exNet = async (h: Harness, command: string): Promise<void> => {
  ex(h, command);
  await settle(h);
};
const editorSets = (h: Harness, key: string, value: string): void => {
  h.editor = (path) => {
    const r = setSetting(path, key, value);
    if (!r.ok) {
      throw new Error(r.error);
    }
  };
};
const server = (api: FakeApi): Env => ({ apiUrl: api.url() });
const withApis = async (n: number, body: (apis: FakeApi[]) => Promise<void>): Promise<void> => {
  const apis = Array.from({ length: n }, () => FakeApi.start());
  try {
    await body(apis);
  } finally {
    apis.forEach((a) => a.stop());
  }
};

test("a token in settings.toml is sent with every api request", async () => {
  await withApis(1, async ([api]) => {
    if (api === undefined) {
      return;
    }
    api.requireToken(TOKEN);
    const h = Harness.withNotes(100, 30);
    set(h, "api_token", TOKEN);
    await live(h, server(api));
    expect(pulled(api)).toBe(true);
    expect(pill(h)).toBe("synced · just now");
    expect(calls(api).length).toBeGreaterThan(0);
    expect(calls(api).every((c) => c.authorization === BEARER)).toBe(true);
    expect(screen(h)).not.toContain(TOKEN);
    expect(blocked(h)).toEqual([]);
  });
});

test("without a token nothing is sent and an open server syncs as before", async () => {
  await withApis(1, async ([api]) => {
    if (api === undefined) {
      return;
    }
    const h = Harness.withNotes(100, 30);
    await live(h, server(api));
    expect(pulled(api)).toBe(true);
    expect(calls(api).every((c) => c.authorization === null)).toBe(true);
    expect(pill(h).startsWith("synced")).toBe(true);
    expect(readFileSync(settingsPath(h), "utf8")).toBe(TEMPLATE);
    expect(fileMode(settingsPath(h))).toBe(0o600);
  });
});

test("a 401 reads as api token rejected and saving the right token recovers the sync", async () => {
  await withApis(1, async ([api]) => {
    if (api === undefined) {
      return;
    }
    api.requireToken(TOKEN);
    const h = Harness.withNotes(100, 30);
    await live(h, server(api));
    expect(pill(h)).toBe("api token rejected · check settings");
    editorSets(h, "api_token", TOKEN);
    await exNet(h, "settings");
    expect(h.edits).toBe(1);
    expect(storedToken(h)).toBe(TOKEN);
    expect(pill(h)).toBe("synced · just now");
    expect(screen(h)).not.toContain(TOKEN);
    let before = calls(api).length;
    await exNet(h, "sync");
    expect(pill(h).startsWith("synced")).toBe(true);
    let after = calls(api).slice(before);
    expect(after.length).toBeGreaterThan(0);
    expect(after.every((c) => c.authorization === BEARER)).toBe(true);
    before = calls(api).length;
    const again = h.relaunch();
    await live(again, server(api));
    expect(pill(again).startsWith("synced")).toBe(true);
    after = calls(api).slice(before);
    expect(after.length > 0 && after.every((c) => c.authorization === BEARER)).toBe(true);
  });
});

test("a new server in settings.toml moves sync there without a restart", async () => {
  await withApis(2, async ([first, second]) => {
    if (first === undefined || second === undefined) {
      return;
    }
    const h = Harness.withNotes(100, 30);
    set(h, "server_url", first.url());
    await live(h, {});
    expect(pulled(first)).toBe(true);
    expect(h.app.sync.server).toBe(first.url());
    editorSets(h, "server_url", second.url());
    await exNet(h, "settings");
    expect(h.app.sync.server).toBe(second.url());
    expect(pulled(second)).toBe(true);
    expect(pill(h).startsWith("synced")).toBe(true);
    expect(blocked(h)).toEqual([]);
  });
});

test("the environment wins, is never written, and a save does not override it", async () => {
  await withApis(2, async ([api, elsewhere]) => {
    if (api === undefined || elsewhere === undefined) {
      return;
    }
    api.requireToken(TOKEN);
    const h = Harness.withNotes(100, 30);
    set(h, "api_token", "stored-and-wrong");
    set(h, "server_url", elsewhere.url());
    await live(h, { ...server(api), apiToken: TOKEN });
    expect(pill(h)).toBe("synced · just now");
    expect(calls(api).every((c) => c.authorization === BEARER)).toBe(true);
    expect(elsewhere.calls()).toEqual([]);
    editorSets(h, "api_token", "also-wrong");
    await exNet(h, "settings");
    await exNet(h, "sync");
    expect(calls(api).every((c) => c.authorization === BEARER)).toBe(true);
    const text = readFileSync(settingsPath(h), "utf8");
    expect(text).not.toContain(TOKEN);
    expect(text).toContain("also-wrong");
  });
});

test("a broken save keeps the last good values and says where", async () => {
  await withApis(1, async ([api]) => {
    if (api === undefined) {
      return;
    }
    api.requireToken(TOKEN);
    const h = Harness.withNotes(100, 30);
    set(h, "api_token", TOKEN);
    await live(h, server(api));
    expect(pill(h)).toBe("synced · just now");
    h.editor = (path) => writeFileSync(path, readFileSync(path, "utf8").replace('server_url = ""', "server_url = 7"));
    await exNet(h, "settings");
    expect(flat(h)).toContain("settings.toml:2: server_url: expected a string");
    const before = calls(api).length;
    await exNet(h, "sync");
    expect(calls(api).slice(before).every((c) => c.authorization === BEARER)).toBe(true);
    expect(pill(h)).toBe("synced · just now");
    h.editor = (path) => writeFileSync(path, readFileSync(path, "utf8").replace("server_url = 7", 'server_url = ""'));
    await exNet(h, "settings");
    expect(flat(h)).not.toContain("settings.toml:2");
  });
});

test("a settings file readable by others is tightened and the owner is told", async () => {
  await withApis(1, async ([api]) => {
    if (api === undefined) {
      return;
    }
    const h = Harness.withNotes(100, 30);
    await live(h, server(api));
    h.editor = (path) => chmodSync(path, 0o644);
    await exNet(h, "settings");
    expect(flat(h)).toContain("settings.toml was readable by others; it is owner-only (0600) again");
    expect(fileMode(settingsPath(h))).toBe(0o600);
  });
});

test("colon settings opens settings.toml from any page", () => {
  const h = Harness.withNotes(100, 30);
  ex(h, "settings");
  expect(h.edits).toBe(1);
  newNote(h);
  ex(h, "settings");
  expect(h.edits).toBe(2);
  expect(pages(h)).toEqual(["list", "new note (1)"]);
  runCommand(h, "settings.edit");
  expect(h.edits).toBe(3);
  expect(findCommand("settings.open")).toBeNull();
});

const PREVIEW_PATH = "/api/hnotes/hn-a/pages/p1/blobs/preview?v=2026-09-03";
type Guard = "all" | "preview" | "none";

const previewApi = (guard: Guard): FakeApi => {
  const api = FakeApi.start();
  const remote = api.remote();
  remote.setHnotes([{ id: "hn-a", title: "Whiteboard", previewUrl: null, isPinned: false, layout: "pages", createdAt: "2026-09-01T00:00:00Z", updatedAt: "2026-09-03T00:00:00Z" }]);
  remote.setPages("hn-a", [{ id: "p1", hnoteId: "hn-a", position: 0, previewUrl: `{origin}${PREVIEW_PATH}`, drawingUrl: null, backgroundUrl: null, template: "blank", images: [], createdAt: "2026-09-01T00:00:00Z", updatedAt: "2026-09-03T00:00:00Z" }]);
  remote.setBlob(PREVIEW_PATH.split("?")[0] ?? "", "image/png", writtenPagePng(612, 792));
  api.script((call) => {
    const guarded = guard === "all" || (guard === "preview" && call.url.startsWith(PREVIEW_PATH));
    return guarded && call.authorization !== BEARER ? replyError(401, "UNAUTHORIZED", "missing or invalid api token") : null;
  });
  return api;
};

const launchPreview = async (api: FakeApi, token: string | null): Promise<Harness> => {
  const h = Harness.withNotes(120, 40, []);
  await live(h, token === null ? { testApiUrl: api.url() } : { testApiUrl: api.url(), apiToken: token });
  await openHnoteRow(h, "Whiteboard");
  return h;
};

const previewCalls = (api: FakeApi): Call[] => api.calls().filter((c) => c.url.startsWith(PREVIEW_PATH));

const rendered = async (h: Harness): Promise<boolean> => {
  const painted = (await coloured(h, PAPER)).length > 0;
  const decoded = [...h.app.attach.info].some(([src, info]) => src.startsWith(PREVIEW_SOURCE) && info.ok && info.data.t === "image" && info.data.width === 612);
  return decoded && painted;
};

test("a handwritten page preview on the api is fetched with the stored token and renders", async () => {
  const api = previewApi("all");
  try {
    const h = await launchPreview(api, TOKEN);
    expect(await rendered(h)).toBe(true);
    let seen = previewCalls(api);
    expect(seen.length).toBe(1);
    expect(seen[0]?.authorization).toBe(BEARER);
    key(h, "r");
    await net(h);
    expect(await rendered(h)).toBe(true);
    seen = previewCalls(api);
    expect(seen.length).toBe(2);
    expect(seen[1]?.url).toContain("retry=1");
    expect(seen[1]?.authorization).toBe(BEARER);
    expect(blocked(h)).toEqual([]);
  } finally {
    api.stop();
  }
});

test("without a token the preview is fetched plainly and still renders against an open server", async () => {
  const api = previewApi("none");
  try {
    const h = await launchPreview(api, null);
    expect(await rendered(h)).toBe(true);
    const seen = previewCalls(api);
    expect(seen.length).toBe(1);
    expect(seen[0]?.authorization).toBeNull();
  } finally {
    api.stop();
  }
});

test("a preview the server rejects shows the retry placeholder, not a broken image", async () => {
  const api = previewApi("preview");
  try {
    const h = await launchPreview(api, null);
    const s = screen(h);
    expect(s).toContain("page 1 — preview could not load");
    expect(s).toContain("[ retry page 1 ]");
    expect((await coloured(h, PAPER)).length).toBe(0);
    expect(previewCalls(api).length).toBe(1);
  } finally {
    api.stop();
  }
});
