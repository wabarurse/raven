import { afterEach, expect, test } from "bun:test";
import { AUTOSAVE_MS } from "../../src/app/app";
import { advance, click, key, newNote, paste, stored, text, typeText } from "../kit/drive";
import { FakeApi } from "../kit/fakeApi";
import { blocked, connect, Harness } from "../kit/harness";
import { count, editorRows, find, styleAt } from "../kit/look";
import { replyError } from "../kit/reply";

const APPS: [string, string, string, string][] = [
  ["notion", "NO", "https://app.notion.com/p/Roadmap-1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d", "Roadmap"],
  ["slack", "SL", "https://acme.slack.com/archives/C024BE91L/p1700000000000123", "#C024BE91L"],
  ["linear", "LI", "https://linear.app/wabarurse/issue/WAB-231/app-links", "WAB-231"],
  ["github", "GH", "https://github.com/wabarurse/twozero2/pull/41", "wabarurse/twozero2#41"],
];
const CLAUDE = "https://claude.ai/chat/1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d";
const COMMIT = "https://github.com/wabarurse/twozero2/commit/6869b45f1c2d3e4a5b6c7d8e9f0a1b2c3d4e5f6a";
const PR = APPS[3]?.[2] ?? "";
const apis: FakeApi[] = [];
afterEach(() => apis.splice(0).forEach((a) => a.stop()));

test("pasting one url per app writes a labelled link and renders the app's tag", () => {
  const api = FakeApi.start();
  apis.push(api);
  api.script((call) => (call.path().startsWith("/api/connections/linear/issues/") ? replyError(404, "NOT_FOUND", "nope") : null));
  const h = Harness.withNotes(120, 40);
  connect(h, { testApiUrl: api.url() });
  newNote(h);
  typeText(h, "wab231");
  key(h, "enter");
  for (const [app, , url] of APPS) {
    typeText(h, `${app} `);
    paste(h, url);
    key(h, "enter");
  }
  typeText(h, "other ");
  paste(h, "https://example.com/x");
  key(h, "enter");
  typeText(h, "dropped ");
  paste(h, CLAUDE);
  key(h, "enter");
  const want = ["wab231", ...APPS.map(([app, tag, , label]) => `${app} ${tag} ${label}`), "other https://example.com/x", `dropped ${CLAUDE}`, ""];
  expect(editorRows(h)).toEqual(want);
  for (const [app, tag, url, label] of APPS) {
    const at = find(h, `${app} ${tag} ${label}`);
    if (at === null) {
      throw new Error(`${app} is on screen`);
    }
    const tagAt = at[0] + app.length + 1;
    expect(styleAt(h, tagAt, at[1]).fg).not.toBe(styleAt(h, at[0], at[1]).fg);
    click(h, tagAt + 3 + 1, at[1]);
    expect(h.opened[h.opened.length - 1]).toBe(url);
  }
  const ex = find(h, "https://example.com/x");
  click(h, (ex?.[0] ?? 0) + 9, ex?.[1] ?? 0);
  expect(h.opened[h.opened.length - 1]).toBe("https://example.com/x");
  expect(h.opened.length).toBe(APPS.length + 1);
  expect(api.apiCalls().filter((c) => c.path().includes("/linear/"))).toEqual([]);
  typeText(h, `explicit [the PR](${PR}) and bare ${COMMIT} done`);
  key(h, "enter");
  const rows = editorRows(h);
  expect(rows.slice(-2)).toEqual(["explicit GH the PR and bare GH wabarurse/twozero2@6869b45 done", ""]);
  expect(count(h, "GH ")).toBe(3);
  const gh = find(h, "github GH");
  click(h, (gh?.[0] ?? 0) + 1, gh?.[1] ?? 0);
  expect(editorRows(h)[4]).toBe(`github [wabarurse/twozero2#41](${PR})`);
  const markdown = ["wab231", ...APPS.map(([app, , url, label]) => `${app} [${label}](${url})`), "other https://example.com/x", `dropped ${CLAUDE}`, `explicit [the PR](${PR}) and bare ${COMMIT} done`, ""];
  advance(h, AUTOSAVE_MS);
  expect(stored(h, "new note (1)")).toBe(markdown.join("\n"));
  expect(blocked(h)).toEqual([]);
});

test("an address pasted into code or a link being written stays an address", () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  typeText(h, "[the PR](");
  paste(h, PR);
  key(h, "end");
  key(h, "enter");
  typeText(h, "```");
  key(h, "enter");
  paste(h, PR);
  expect(text(h).startsWith(`[the PR](${PR})\n\`\`\`\n${PR}`)).toBe(true);
  expect(h.syncSent).toEqual([]);
});
