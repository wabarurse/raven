import { createHash } from "node:crypto";
import { z } from "zod";

const folderBody = z.object({
  id: z.string(),
  parentId: z.string().nullable(),
  name: z.string(),
  createdAt: z.string(),
  editedAt: z.string(),
  baseRevision: z.number(),
  deleted: z.boolean().optional(),
});

const notebookBody = z.object({
  id: z.string(),
  title: z.string(),
  pageCount: z.number(),
  coverTone: z.string(),
  manifestHash: z.string(),
  pages: z.array(z.object({ id: z.string(), hash: z.string() })),
  assets: z.array(z.string()),
  createdAt: z.string(),
  editedAt: z.string(),
  baseRevision: z.number(),
  folderId: z.string().nullable().optional(),
});

const pushBody = z.object({ folders: z.array(folderBody).default([]), notebooks: z.array(notebookBody).default([]) });

export type StoredRow = z.infer<typeof notebookBody> & { revision: number; folderId: string | null };

export type StoredFolder = {
  id: string;
  parentId: string | null;
  name: string;
  createdAt: string;
  editedAt: string;
  revision: number;
};

export type FakeServer = {
  url: string;
  rows: Map<string, StoredRow>;
  deleted: Map<string, number>;
  folders: Map<string, StoredFolder>;
  deletedFolders: Map<string, number>;
  blobs: Map<string, number>;
  log: string[];
  pushes: { folders: string[]; notebooks: string[] }[];
  failPushFor: Set<string>;
  failBlobsFor: Set<string>;
  ownerRenamesFolder: (id: string, name: string) => void;
  ownerMovesNotebook: (id: string, folderId: string | null) => void;
  ownerCreatesFolder: (name: string, parentId: string | null) => string;
  stop: () => void;
};

const envelope = (data: unknown, status = 200): Response => Response.json({ data }, { status });
const problem = (status: number, code: string, message: string): Response => Response.json({ code, message }, { status });

export const startFakeServer = (): FakeServer => {
  const rows = new Map<string, StoredRow>();
  const deleted = new Map<string, number>();
  const folders = new Map<string, StoredFolder>();
  const deletedFolders = new Map<string, number>();
  const blobs = new Map<string, number>();
  const log: string[] = [];
  const pushes: { folders: string[]; notebooks: string[] }[] = [];
  const failPushFor = new Set<string>();
  const failBlobsFor = new Set<string>();
  let revision = 0;
  let clock = Date.parse("2026-12-21T00:00:00Z");
  const tick = (): string => new Date((clock += 1000)).toISOString();

  const siblingTaken = (parentId: string | null, name: string, except: string): boolean =>
    [...folders.values()].some((folder) => folder.id !== except && folder.parentId === parentId && folder.name.toLowerCase() === name.toLowerCase());

  const uniqueName = (parentId: string | null, name: string, id: string): string => {
    let candidate = name;
    let n = 2;
    while (siblingTaken(parentId, candidate, id)) candidate = `${name} ${String(n++)}`;
    return candidate;
  };

  const applyFolder = (input: z.infer<typeof folderBody>): Response | { id: string; status: string; revision: number; server?: StoredFolder } => {
    const id = input.id.toLowerCase();
    const parentId = input.parentId?.toLowerCase() ?? null;
    if (input.name.trim().length === 0 || input.name.length > 200) return problem(400, "VALIDATION", "folder name must be 1 to 200 characters");
    if (parentId !== null && !folders.has(parentId)) return problem(400, "VALIDATION", "parentId must be an existing folder");
    const existing = folders.get(id);
    if (existing === undefined) {
      const name = uniqueName(parentId, input.name.trim(), id);
      revision += 1;
      const row = { id, parentId, name, createdAt: input.createdAt, editedAt: input.editedAt, revision };
      folders.set(id, row);
      return name === input.name.trim() ? { id, status: "applied", revision } : { id, status: "applied", revision, server: row };
    }
    if (existing.parentId === parentId && existing.name.toLowerCase() === input.name.trim().toLowerCase()) return { id, status: "applied", revision: existing.revision };
    const wins = input.baseRevision === existing.revision || Date.parse(input.editedAt) > Date.parse(existing.editedAt);
    if (!wins) return { id, status: "rejected", revision: existing.revision, server: existing };
    revision += 1;
    const row = { ...existing, parentId, name: uniqueName(parentId, input.name.trim(), id), editedAt: input.editedAt, revision };
    folders.set(id, row);
    return { id, status: "applied", revision };
  };

  const server = Bun.serve({
    port: 0,
    fetch: async (request) => {
      const url = new URL(request.url);
      const path = url.pathname;
      log.push(`${request.method} ${path}`);
      if (request.method === "GET" && path === "/api/inknotes/sync/pull") {
        return envelope({
          notebooks: [...rows.values()],
          deleted: [...deleted.entries()].map(([id, rev]) => ({ id, revision: rev })),
          folders: [...folders.values()],
          deletedFolders: [...deletedFolders.entries()].map(([id, rev]) => ({ id, revision: rev })),
          revision,
        });
      }
      const blob = /^\/api\/inknotes\/([^/]+)\/blobs\/(manifest|page|asset)\/(.+)$/.exec(path);
      if (request.method === "PUT" && blob !== null) {
        const [, notebook = "", kind = "", rest = ""] = blob;
        if (failBlobsFor.has(notebook)) return problem(400, "VALIDATION", "blob refused");
        const data = new Uint8Array(await request.arrayBuffer());
        const parts = rest.split("/");
        const want = parts[parts.length - 1] ?? "";
        const got = createHash("sha256").update(data).digest("hex");
        if (got !== want) return problem(400, "VALIDATION", "blob bytes do not match the SHA-256 in its name");
        const name = kind === "page" ? `page/${parts[0] ?? ""}/${want}` : `${kind}/${want}`;
        blobs.set(`${notebook}/${name}`, data.length);
        return envelope({ key: `inknotes/${notebook}/${name}` });
      }
      if (request.method === "POST" && path === "/api/inknotes/sync/push") {
        const parsed = pushBody.safeParse(await request.json());
        if (!parsed.success) return problem(400, "VALIDATION", "invalid JSON body");
        pushes.push({ folders: parsed.data.folders.map((folder) => folder.name), notebooks: parsed.data.notebooks.map((notebook) => notebook.title) });
        const folderResults: unknown[] = [];
        for (const input of parsed.data.folders) {
          const done = applyFolder(input);
          if (done instanceof Response) return done;
          folderResults.push(done);
        }
        const results: unknown[] = [];
        for (const first of parsed.data.notebooks) {
          if (failPushFor.has(first.id)) return problem(500, "INTERNAL", "boom");
          const missing = [
            `${first.id}/manifest/${first.manifestHash}`,
            ...first.pages.map((page) => `${first.id}/page/${page.id}/${page.hash}`),
            ...first.assets.map((asset) => `${first.id}/asset/${asset}`),
          ].filter((key) => !blobs.has(key));
          if (missing.length > 0) return problem(400, "TEST", `a listed file was not uploaded first: ${missing[0] ?? ""}`);
          const folderId = first.folderId?.toLowerCase() ?? null;
          if (folderId !== null && !folders.has(folderId)) return problem(400, "VALIDATION", "folderId must be an existing folder");
          const existing = rows.get(first.id);
          const tombstone = deleted.get(first.id);
          const current = existing?.revision ?? tombstone;
          if (current !== undefined && first.baseRevision !== current && Date.parse(first.editedAt) <= Date.parse(existing?.editedAt ?? "1970-01-01T00:00:00Z")) {
            results.push({ id: first.id, status: "rejected", revision: current });
            continue;
          }
          revision += 1;
          deleted.delete(first.id);
          const kept = first.folderId === undefined ? (existing?.folderId ?? null) : folderId;
          rows.set(first.id, { ...first, folderId: kept, revision });
          results.push({ id: first.id, status: "applied", revision, folderId: kept });
        }
        return envelope({ results, folderResults });
      }
      return new Response("not found", { status: 404 });
    },
  });

  return {
    url: `http://localhost:${String(server.port)}`,
    rows,
    deleted,
    folders,
    deletedFolders,
    blobs,
    log,
    pushes,
    failPushFor,
    failBlobsFor,
    ownerRenamesFolder: (id, name) => {
      const row = folders.get(id);
      if (row === undefined) throw new Error(`no folder ${id}`);
      revision += 1;
      folders.set(id, { ...row, name, editedAt: tick(), revision });
    },
    ownerMovesNotebook: (id, folderId) => {
      const row = rows.get(id);
      if (row === undefined) throw new Error(`no notebook ${id}`);
      revision += 1;
      rows.set(id, { ...row, folderId, editedAt: tick(), revision });
    },
    ownerCreatesFolder: (name, parentId) => {
      revision += 1;
      const id = crypto.randomUUID();
      folders.set(id, { id, parentId, name, createdAt: tick(), editedAt: tick(), revision });
      return id;
    },
    stop: () => { void server.stop(true); },
  };
};
