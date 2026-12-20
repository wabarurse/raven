import { createHash } from "node:crypto";
import { z } from "zod";

const pushBody = z.object({
  notebooks: z.array(
    z.object({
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
    }),
  ),
});

export type StoredRow = {
  id: string;
  title: string;
  pageCount: number;
  coverTone: string;
  manifestHash: string;
  pages: { id: string; hash: string }[];
  assets: string[];
  createdAt: string;
  editedAt: string;
  revision: number;
};

export type FakeServer = {
  url: string;
  rows: Map<string, StoredRow>;
  deleted: Map<string, number>;
  blobs: Map<string, number>;
  log: string[];
  failPushFor: Set<string>;
  failBlobsFor: Set<string>;
  loseNextPushAnswerFor: Set<string>;
  stop: () => void;
};

const envelope = (data: unknown, status = 200): Response => Response.json({ data }, { status });
const problem = (status: number, code: string, message: string): Response => Response.json({ code, message }, { status });

export const startFakeServer = (): FakeServer => {
  const rows = new Map<string, StoredRow>();
  const deleted = new Map<string, number>();
  const blobs = new Map<string, number>();
  const log: string[] = [];
  const failPushFor = new Set<string>();
  const failBlobsFor = new Set<string>();
  const loseNextPushAnswerFor = new Set<string>();
  let revision = 0;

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
        const first = parsed.success ? parsed.data.notebooks[0] : undefined;
        if (first === undefined) return problem(400, "VALIDATION", "invalid JSON body");
        if (failPushFor.has(first.id)) return problem(500, "INTERNAL", "boom");
        const missing = [
          `${first.id}/manifest/${first.manifestHash}`,
          ...first.pages.map((page) => `${first.id}/page/${page.id}/${page.hash}`),
          ...first.assets.map((asset) => `${first.id}/asset/${asset}`),
        ].filter((key) => !blobs.has(key));
        if (missing.length > 0) return problem(400, "TEST", `a listed file was not uploaded first: ${missing[0] ?? ""}`);
        const existing = rows.get(first.id);
        const tombstone = deleted.get(first.id);
        const current = existing?.revision ?? tombstone;
        if (current !== undefined && first.baseRevision !== current && Date.parse(first.editedAt) <= Date.parse(existing?.editedAt ?? "1970-01-01T00:00:00Z")) {
          return envelope({ results: [{ id: first.id, status: "rejected", revision: current, conflict: true, server: existing }] });
        }
        revision += 1;
        deleted.delete(first.id);
        rows.set(first.id, { ...first, revision });
        if (loseNextPushAnswerFor.delete(first.id)) return problem(502, "BAD_GATEWAY", "the answer was lost on the way back");
        return envelope({ results: [{ id: first.id, status: "applied", revision }] });
      }
      return new Response("not found", { status: 404 });
    },
  });

  return { url: `http://localhost:${String(server.port)}`, rows, deleted, blobs, log, failPushFor, failBlobsFor, loseNextPushAnswerFor, stop: () => { void server.stop(true); } };
};
