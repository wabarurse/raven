import { describe, expect, test } from "bun:test";
import type { Converted } from "../src/convert.ts";
import { classify, decide } from "../src/plan.ts";
import type { Existence } from "../src/plan.ts";
import type { Flags } from "../src/plan.ts";
import type { RemoteNotebook, Snapshot } from "../src/server.ts";

const id = "6c63ffac-2282-5c72-903b-0a3b71c5ac41";
const hash = (letter: string): string => letter.repeat(64);

const local: Converted = {
  notebookId: id,
  title: "math117 / x",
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
  ...patch,
});

const snapshot = (remote: RemoteNotebook | null, deleted = false): Snapshot => ({
  notebooks: new Map(remote === null ? [] : [[id, remote]]),
  deleted: new Map(deleted ? [[id, { id, revision: 9 }]] : []),
});

const flags = (patch: Partial<Flags> = {}): Flags => ({ update: false, overwriteDeviceEdits: false, ...patch });

type Row = { name: string; remote: RemoteNotebook | null; deleted?: boolean; seen?: boolean; flags?: Partial<Flags>; existence: Existence; action: string; base?: number };

const rows: Row[] = [
  { name: "not on the server", remote: null, existence: "new", action: "import", base: 0 },
  { name: "identical on the server", remote: remoteOf({}), existence: "same", action: "skip" },
  { name: "identical, with --update, nothing to replace", remote: remoteOf({}), flags: { update: true }, existence: "same", action: "skip" },
  { name: "different title, no --update", remote: remoteOf({ title: "Other" }), existence: "differs", action: "skip" },
  { name: "different page, --update", remote: remoteOf({ pages: [] }), flags: { update: true }, existence: "differs", action: "update", base: 7 },
  { name: "edited on a device, --update alone keeps it", remote: remoteOf({ title: "x", editedAt: "2024-01-01T00:00:00Z" }), flags: { update: true }, existence: "differs", action: "skip" },
  { name: "edited on a device, --update --overwrite-device-edits", remote: remoteOf({ title: "x", editedAt: "2024-01-01T00:00:00Z" }), flags: { update: true, overwriteDeviceEdits: true }, existence: "differs", action: "update", base: 7 },
  { name: "deleted on the server", remote: null, deleted: true, existence: "deleted", action: "skip" },
  { name: "deleted on the server, --update brings it back", remote: null, deleted: true, flags: { update: true }, existence: "deleted", action: "update", base: 9 },
  { name: "the same notebook twice in one run", remote: null, seen: true, existence: "duplicate", action: "skip" },
];

describe("what a run does with a notebook", () => {
  test.each(rows)("$name", (row) => {
    const server = snapshot(row.remote, row.deleted ?? false);
    const existence = classify(local, server, new Set(row.seen === true ? [id] : []));
    expect(existence).toBe(row.existence);
    const decision = decide(existence, local, server, flags(row.flags));
    expect(decision.action).toBe(row.action === "import" || row.action === "update" ? row.action : "skip");
    if (row.base !== undefined && decision.action !== "skip") expect(decision.baseRevision).toBe(row.base);
  });
});
