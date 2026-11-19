import { expect, test } from "bun:test";
import { flat, key, typeText } from "../kit/drive";
import { FakeApi } from "../kit/fakeApi";
import { connect, Harness, net } from "../kit/harness";
import { openHnoteRow } from "../kit/hnotes";

test("a handwritten note is linked to a note and unlinked again, as desktop's link picker does (POST and DELETE /api/links)", async () => {
  const api = FakeApi.start();
  try {
    api.remote().setHnotes([{ id: "hn-a", title: "Whiteboard", previewUrl: null, isPinned: false, createdAt: "2026-09-01T00:00:00Z", updatedAt: "2026-09-03T00:00:00Z" }]);
    api.remote().setPages("hn-a", []);
    const h = Harness.withNotes(120, 40, [["Plan", "body"], ["Other", "x"]]);
    connect(h, { testApiUrl: api.url() });
    await net(h);
    await openHnoteRow(h, "Whiteboard");
    await net(h);
    typeText(h, ":link");
    key(h, "enter");
    expect(flat(h)).toContain("no links yet");
    typeText(h, ":link Pl");
    key(h, "tab");
    expect(h.app.shell.row.input?.text).toBe("link Plan");
    key(h, "enter");
    await net(h);
    const posts = api.apiCalls().filter((c) => c.method === "POST" && c.path() === "/api/links");
    expect(posts.length).toBe(1);
    const plan = h.app.notes.find((n) => n.title === "Plan")?.id ?? "";
    expect(JSON.parse(new TextDecoder().decode(posts[0]?.body))).toEqual({ entity_a_type: "hnote", entity_a_id: "hn-a", entity_b_type: "note", entity_b_id: plan });
    typeText(h, ":link");
    key(h, "enter");
    expect(flat(h)).toContain("linked: Plan");
    typeText(h, ":unlink P");
    key(h, "tab");
    expect(h.app.shell.row.input?.text).toBe("unlink Plan");
    key(h, "enter");
    await net(h);
    expect(api.apiCalls().filter((c) => c.method === "DELETE" && c.path().startsWith("/api/links/")).length).toBe(1);
    typeText(h, ":link");
    key(h, "enter");
    expect(flat(h)).toContain("no links yet");
  } finally {
    api.stop();
  }
});
