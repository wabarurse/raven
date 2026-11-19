import { afterEach, expect, test } from "bun:test";
import { ApiClient, apiErrorText, isTokenRejected } from "../../src/net/api";
import { HttpClient } from "../../src/net/guard";
import {
  bookmarkHnote,
  createLink,
  deleteLink,
  getHnote,
  hnoteImage,
  hnoteIsInfinite,
  hnoteLabel,
  hnotePages,
  HnoteWire,
  linkOther,
  linksFor,
  listHnotes,
  listLinks,
  pageShownUrl,
} from "../../src/net/remote";
import { Secret } from "../../src/store/settings";
import { FakeApi } from "../kit/fakeApi";
import { must } from "./device";

const TOKEN = "p9-token";
const apis: FakeApi[] = [];

afterEach(() => {
  for (const a of apis.splice(0)) {
    a.stop();
  }
});

function start(): FakeApi {
  const a = FakeApi.start();
  apis.push(a);
  return a;
}

function client(api: FakeApi, token: string): ApiClient {
  return new ApiClient(new HttpClient("loopbackOnly"), api.url(), new Secret(token));
}

function seed(api: FakeApi): void {
  const r = api.remote();
  r.addHnote({ id: "hn-a", title: "Whiteboard", createdAt: "2026-09-01T00:00:00Z", updatedAt: "2026-09-03T00:00:00Z" });
  r.addHnote({ id: "hn-b", title: null, createdAt: "2026-09-02T00:00:00Z", updatedAt: "2026-09-04T00:00:00Z" });
  const page = (id: string, position: number, preview: string | null) => ({
    id,
    hnoteId: "hn-a",
    position,
    previewUrl: preview,
    drawingUrl: null,
    backgroundUrl: null,
    template: "blank",
    images: [],
    createdAt: "2026-09-01T00:00:00Z",
    updatedAt: "2026-09-03T00:00:00Z",
  });
  r.setPages("hn-a", [page("p2", 1, null), page("p1", 0, "{origin}/api/hnotes/hn-a/pages/p1/blobs/preview?v=1")]);
  r.setBlob("/api/hnotes/hn-a/pages/p1/blobs/preview", "image/png", new TextEncoder().encode("png bytes"));
}

test("a link names its other end", () => {
  const link = { id: "l", entityAType: "hnote", entityAId: "h", entityBType: "note", entityBId: "n", createdAt: "" };
  expect(linkOther(link, "h")).toEqual(["note", "n"]);
  expect(linkOther(link, "n")).toEqual(["hnote", "h"]);
});

test("a handwritten note without a title is untitled", () => {
  const h = HnoteWire.parse({ id: "a", title: null, createdAt: "x", updatedAt: "y" });
  expect(hnoteLabel(h)).toBe("untitled");
  expect(h.layout).toBe("pages");
  expect(hnoteIsInfinite(h)).toBe(false);
});

test("handwritten notes, their pages and previews come with the token", async () => {
  const api = start();
  api.requireToken(TOKEN);
  seed(api);
  const c = client(api, TOKEN);
  const list = must(await listHnotes(c));
  const one = must(await getHnote(c, "hn-a"));
  const pages = must(await hnotePages(c, "hn-a"));
  const firstPage = pages[0];
  if (firstPage === undefined) {
    throw new Error("pages");
  }
  const url = pageShownUrl(firstPage);
  if (url === null) {
    throw new Error("a preview");
  }
  const bytes = must(await hnoteImage(c, url));
  const pinned = must(await bookmarkHnote(c, "hn-a", true));
  expect(list.map(hnoteLabel)).toEqual(["untitled", "Whiteboard"]);
  expect(hnoteLabel(one)).toBe("Whiteboard");
  expect(pages.map((p) => p.id)).toEqual(["p1", "p2"]);
  expect(firstPage.previewUrl).toBe(`${api.url()}/api/hnotes/hn-a/pages/p1/blobs/preview?v=1`);
  expect(new TextDecoder().decode(bytes)).toBe("png bytes");
  expect(pinned.isPinned).toBe(true);
  const calls = api.apiCalls();
  expect(calls.every((call) => call.authorization === "Bearer p9-token")).toBe(true);
  const patch = calls.find((call) => call.method === "PATCH");
  expect(patch?.json()).toEqual({ is_pinned: true });
});

test("a missing or wrong token is a rejected token", async () => {
  const api = start();
  api.requireToken(TOKEN);
  seed(api);
  const a = await listHnotes(client(api, "wrong"));
  expect(!a.ok && isTokenRejected(a.error)).toBe(true);
  const b = await listLinks(client(api, ""));
  expect(!b.ok && isTokenRejected(b.error)).toBe(true);
});

test("an image elsewhere never gets the token and the guard keeps it on the machine", async () => {
  const api = start();
  const other = start();
  other.remote().setBlob("/api/hnotes/x/preview", "image/png", new TextEncoder().encode("x"));
  const c = client(api, TOKEN);
  const bytes = must(await hnoteImage(c, `${other.url()}/api/hnotes/x/preview`));
  expect(new TextDecoder().decode(bytes)).toBe("x");
  expect(other.calls()[0]?.authorization).toBeNull();
  const refused = await hnoteImage(c, "https://example.com/preview.png");
  expect(!refused.ok && apiErrorText(refused.error).includes("only reach loopback")).toBe(true);
  expect(c.http.blocked()).toEqual(["https://example.com/preview.png"]);
});

test("links are listed, made and removed", async () => {
  const api = start();
  const c = client(api, "");
  const body = { entity_a_type: "hnote", entity_a_id: "hn-a", entity_b_type: "note", entity_b_id: "n1" };
  const made = must(await createLink(c, body));
  const mine = must(await linksFor(c, "note", "n1"));
  const all = must(await listLinks(c));
  must(await deleteLink(c, made.id));
  const after = must(await linksFor(c, "hnote", "hn-a"));
  expect(linkOther(made, "hn-a")).toEqual(["note", "n1"]);
  expect(mine).toEqual([made]);
  expect(all).toEqual([made]);
  expect(after).toEqual([]);
  const post = api.apiCalls().find((call) => call.method === "POST");
  expect(post?.json()).toEqual(body);
  expect(api.apiCalls().some((call) => call.url === "/api/links?entity_type=note&entity_id=n1")).toBe(true);
});
