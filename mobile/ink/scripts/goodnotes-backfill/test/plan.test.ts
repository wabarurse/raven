import { describe, expect, test } from "bun:test";
import type { Converted } from "../src/convert.ts";
import { buildFolderTree } from "../src/folders.ts";
import { folderId } from "../src/paths.ts";
import { classify, decide, resolveFolders } from "../src/plan.ts";
import type { Existence, Flags } from "../src/plan.ts";
import type { RemoteFolder, RemoteNotebook, Snapshot } from "../src/server.ts";

const id = "6c63ffac-2282-5c72-903b-0a3b71c5ac41";
const folder = "11111111-1111-5111-8111-111111111111";
const hash = (letter: string): string => letter.repeat(64);

const local: Converted = {
  notebookId: id,
  title: "Problem Set 8",
  pageCount: 2,
  coverTone: "light",
  createdAt: "2023-11-14T22:13:20Z",
  editedAt: "2023-11-14T22:15:02Z",
  stats: { strokes: 3, pictures: 0, pdfPages: 2, pdfFiles: 1, leftOut: 0 },
  manifest: { path: "m", hash: hash("a"), bytes: 1 },
  pages: [{ id: "99d17258-3ade-5a6c-bdc6-7baab152dca5", hash: hash("b"), path: "p", bytes: 1 }],
  assets: [{ hash: hash("c"), path: "a", bytes: 1 }],
  bytes: 3,
};

const remoteOf = (patch: Partial<RemoteNotebook>): RemoteNotebook => ({
  id,
  title: local.title,
  pageCount: 2,
  coverTone: "light",
  manifestHash: hash("a"),
  pages: [{ id: "99d17258-3ade-5a6c-bdc6-7baab152dca5", hash: hash("b") }],
  assets: [hash("c")],
  editedAt: "2023-11-14T22:15:02Z",
  revision: 7,
  folderId: folder,
  ...patch,
});

const snapshot = (remote: RemoteNotebook | null, deleted = false): Snapshot => ({
  notebooks: new Map(remote === null ? [] : [[id, remote]]),
  deleted: new Map(deleted ? [[id, { id, revision: 9 }]] : []),
  folders: new Map(),
  deletedFolders: new Map(),
});

const flags = (patch: Partial<Flags> = {}): Flags => ({ update: false, overwriteDeviceEdits: false, ...patch });

type Row = { name: string; remote: RemoteNotebook | null; deleted?: boolean; seen?: boolean; flags?: Partial<Flags>; existence: Existence; action: string; base?: number };

const rows: Row[] = [
  { name: "not on the server", remote: null, existence: "new", action: "import", base: 0 },
  { name: "identical on the server, same folder", remote: remoteOf({}), existence: "same", action: "skip" },
  { name: "identical, with --update, nothing to replace", remote: remoteOf({}), flags: { update: true }, existence: "same", action: "skip" },
  { name: "an earlier run's path title and no folder, no --update", remote: remoteOf({ title: "math117 / Problems Sets / Problem Set 8", folderId: null }), existence: "differs", action: "skip" },
  { name: "an earlier run's path title and no folder, --update moves it and renames it", remote: remoteOf({ title: "math117 / Problems Sets / Problem Set 8", folderId: null }), flags: { update: true }, existence: "differs", action: "update", base: 7 },
  { name: "the owner moved it to another folder, --update alone keeps it (edited on a device)", remote: remoteOf({ folderId: "22222222-2222-5222-8222-222222222222", editedAt: "2026-12-21T00:00:00Z" }), flags: { update: true }, existence: "differs", action: "skip" },
  { name: "the owner moved it, --update --overwrite-device-edits puts it back", remote: remoteOf({ folderId: "22222222-2222-5222-8222-222222222222", editedAt: "2026-12-21T00:00:00Z" }), flags: { update: true, overwriteDeviceEdits: true }, existence: "differs", action: "update", base: 7 },
  { name: "different page, --update", remote: remoteOf({ pages: [] }), flags: { update: true }, existence: "differs", action: "update", base: 7 },
  { name: "deleted on the server", remote: null, deleted: true, existence: "deleted", action: "skip" },
  { name: "deleted on the server, --update brings it back", remote: null, deleted: true, flags: { update: true }, existence: "deleted", action: "update", base: 9 },
  { name: "the same notebook twice in one run", remote: null, seen: true, existence: "duplicate", action: "skip" },
];

describe("what a run does with a notebook", () => {
  test.each(rows)("$name", (row) => {
    const server = snapshot(row.remote, row.deleted ?? false);
    const existence = classify(local, folder, server, new Set(row.seen === true ? [id] : []));
    expect(existence).toBe(row.existence);
    const decision = decide(existence, local, folder, server, flags(row.flags));
    expect(decision.action).toBe(row.action === "import" || row.action === "update" ? row.action : "skip");
    if (row.base !== undefined && decision.action !== "skip") expect(decision.baseRevision).toBe(row.base);
  });

  test("the reason a notebook is skipped names what differs", () => {
    const server = snapshot(remoteOf({ title: "math117 / x", folderId: null }));
    const decision = decide("differs", local, folder, server, flags());
    expect(decision.action === "skip" && decision.reason).toContain("title, folder");
  });
});

const remoteFolder = (path: string[], patch: Partial<RemoteFolder> = {}): RemoteFolder => ({
  id: folderId(path),
  parentId: null,
  name: path[path.length - 1] ?? "",
  editedAt: "2000-01-01T00:00:00.000Z",
  revision: 3,
  ...patch,
});

const withFolders = (live: RemoteFolder[], deleted: string[] = []): Snapshot => ({
  ...snapshot(null),
  folders: new Map(live.map((entry) => [entry.id, entry])),
  deletedFolders: new Map(deleted.map((entry) => [entry, { id: entry, revision: 5 }])),
});

const tree = (...paths: string[][]) => {
  const built = buildFolderTree(paths, []);
  if (!built.ok) throw new Error(built.error);
  return built.data;
};

describe("which folders a run creates", () => {
  const nodes = tree(["math117", "Midterm"]);

  test("none on the server: both are new, the child under the parent", () => {
    const resolved = resolveFolders(nodes, withFolders([]));
    expect(resolved.map((entry) => [entry.node.name, entry.state, entry.parentId])).toEqual([
      ["math117", "new", null],
      ["Midterm", "new", folderId(["math117"])],
    ]);
  });

  test("ours from an earlier run are reused, so a rerun creates nothing", () => {
    const resolved = resolveFolders(nodes, withFolders([remoteFolder(["math117"]), remoteFolder(["math117", "Midterm"], { parentId: folderId(["math117"]) })]));
    expect(resolved.map((entry) => entry.state)).toEqual(["exists", "exists"]);
  });

  test("one the owner renamed is still ours by id and is kept, not recreated", () => {
    const resolved = resolveFolders(nodes, withFolders([remoteFolder(["math117"], { name: "Calculus" }), remoteFolder(["math117", "Midterm"], { parentId: folderId(["math117"]) })]));
    expect(resolved.map((entry) => [entry.state, entry.effectiveId])).toEqual([["exists", folderId(["math117"])], ["exists", folderId(["math117", "Midterm"])]]);
  });

  test("a folder the owner made by hand with the same name is reused, and its children go under it", () => {
    const mine = "33333333-3333-4333-8333-333333333333";
    const resolved = resolveFolders(nodes, withFolders([remoteFolder(["x"], { id: mine, name: "MATH117" })]));
    expect(resolved.map((entry) => [entry.state, entry.effectiveId, entry.parentId])).toEqual([
      ["sibling", mine, null],
      ["new", folderId(["math117", "Midterm"]), mine],
    ]);
  });

  test.each([
    ["case", "MATH 117", "math 117"],
    ["extra inner spaces", "Problems  Sets", "Problems Sets"],
    ["spaces around", "  math 117 ", "math 117"],
    ["decomposed accents", "Re\u0301sume\u0301", "R\u00e9sum\u00e9"],
  ])("a hand-made folder that differs only by %s is reused, not made twice", (_label, ownerName, goodnotesName) => {
    const mine = "66666666-6666-4666-8666-666666666666";
    const resolved = resolveFolders(tree([goodnotesName]), withFolders([remoteFolder(["x"], { id: mine, name: ownerName })]));
    expect(resolved.map((entry) => [entry.state, entry.effectiveId])).toEqual([["sibling", mine]]);
  });

  test("a same-named folder under another parent is not a sibling", () => {
    const other = "44444444-4444-4444-8444-444444444444";
    const resolved = resolveFolders(nodes, withFolders([remoteFolder(["x"], { id: other, name: "math117" }), remoteFolder(["x"], { id: "55555555-5555-4555-8555-555555555555", name: "Midterm", parentId: other })]));
    expect(resolved.map((entry) => entry.state)).toEqual(["sibling", "sibling"]);
    const elsewhere = resolveFolders(tree(["other"]), withFolders([remoteFolder(["x"], { id: other, name: "math117" })]));
    expect(elsewhere.map((entry) => entry.state)).toEqual(["new"]);
  });

  test("one the owner deleted is not brought back, its notebooks go to the folder above", () => {
    const resolved = resolveFolders(nodes, withFolders([remoteFolder(["math117"])], [folderId(["math117", "Midterm"])]));
    expect(resolved.map((entry) => [entry.state, entry.effectiveId])).toEqual([["exists", folderId(["math117"])], ["deleted", folderId(["math117"])]]);
  });
});
