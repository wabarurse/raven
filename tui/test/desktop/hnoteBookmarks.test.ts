import { expect, test } from "bun:test";
import { hnoteLabel } from "../../src/net/remote";
import { hnoteAt } from "../../src/app/screens/list";
import { ex, key, screen } from "../kit/drive";
import { FakeApi } from "../kit/fakeApi";
import { connect, Harness, net } from "../kit/harness";
import { hnoteRows, showHnotes } from "../kit/hnotes";

const hnote = (id: string, title: string, updated: string, pinned: boolean): { [k: string]: string | boolean | null } => ({ id, title, previewUrl: null, isPinned: pinned, createdAt: "2026-09-01T00:00:00Z", updatedAt: updated });

test("handwritten notes: bookmarked first, b toggles the bookmark through PATCH, :bookmarks and :sort as desktop's HnoteList", async () => {
  const api = FakeApi.start();
  try {
    api.remote().setHnotes([hnote("hn-a", "Whiteboard", "2026-09-03T00:00:00Z", false), hnote("hn-b", "Sketch", "2026-09-04T00:00:00Z", false), hnote("hn-c", "Atlas", "2026-09-02T00:00:00Z", true)]);
    const h = Harness.withNotes(120, 40, []);
    connect(h, { testApiUrl: api.url() });
    await net(h);
    await showHnotes(h);
    expect(hnoteRows(h)).toEqual(["Atlas", "Sketch", "Whiteboard"]);
    expect(screen(h)).toContain("\u{f02e} \u{f040} Atlas");
    key(h, "G");
    const last = hnoteAt(h.app, h.app.list.selected);
    expect(last === null ? "" : hnoteLabel(last)).toBe("Whiteboard");
    key(h, "b");
    await net(h);
    expect(api.apiCalls().some((c) => c.method === "PATCH" && c.path() === "/api/hnotes/hn-a")).toBe(true);
    expect(hnoteRows(h).slice(0, 2).sort()).toEqual(["Atlas", "Whiteboard"]);
    ex(h, "bookmarks");
    expect(hnoteRows(h).sort()).toEqual(["Atlas", "Whiteboard"]);
    expect(screen(h)).toContain("[hnote bookmarks]");
    key(h, "q");
    ex(h, "sort title");
    expect(hnoteRows(h)).toEqual(["Atlas", "Whiteboard", "Sketch"]);
    expect(h.app.list.sort).toBe("updated");
  } finally {
    api.stop();
  }
});
