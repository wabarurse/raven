import { z } from "zod";
import { fail, messageOf, ok } from "./result.ts";
import type { Result } from "./result.ts";

export const DEFAULT_SERVER = "https://0x2e82a.tailc92ff8.ts.net:8443";
export const UNREACHABLE = "can't reach server — on tailscale?";

const pageRefSchema = z.object({ id: z.string(), hash: z.string() });

const remoteNotebookSchema = z.object({
  id: z.string(),
  title: z.string().default(""),
  pageCount: z.number().default(0),
  coverTone: z.string().default("dark"),
  manifestHash: z.string().default(""),
  pages: z.array(pageRefSchema).default([]),
  assets: z.array(z.string()).default([]),
  editedAt: z.string(),
  revision: z.number().default(0),
  folderId: z.string().nullable().default(null),
});

const remoteFolderSchema = z.object({
  id: z.string(),
  parentId: z.string().nullable().default(null),
  name: z.string().default(""),
  editedAt: z.string(),
  revision: z.number().default(0),
});

const pullSchema = z.object({
  data: z.object({
    notebooks: z.array(remoteNotebookSchema).default([]),
    deleted: z.array(z.object({ id: z.string(), revision: z.number().default(0) })).default([]),
    folders: z.array(remoteFolderSchema).default([]),
    deletedFolders: z.array(z.object({ id: z.string(), revision: z.number().default(0) })).default([]),
    revision: z.number().default(0),
  }),
});

const pushSchema = z.object({
  data: z.object({
    results: z.array(z.object({ id: z.string(), status: z.string(), revision: z.number().default(0), server: remoteNotebookSchema.optional() })),
    folderResults: z.array(z.object({ id: z.string(), status: z.string(), revision: z.number().default(0), server: remoteFolderSchema.optional() })).default([]),
  }),
});

const errorSchema = z.object({ message: z.string().optional(), code: z.string().optional() });

export type RemoteNotebook = z.infer<typeof remoteNotebookSchema>;
export type Tombstone = { id: string; revision: number };
export type RemoteFolder = z.infer<typeof remoteFolderSchema>;
export type Snapshot = {
  notebooks: Map<string, RemoteNotebook>;
  deleted: Map<string, Tombstone>;
  folders: Map<string, RemoteFolder>;
  deletedFolders: Map<string, Tombstone>;
};

export type PushFolder = {
  id: string;
  parentId: string | null;
  name: string;
  createdAt: string;
  editedAt: string;
  baseRevision: number;
};

export type FolderPushOutcome = { id: string; status: string; revision: number; server: RemoteFolder | null };

export type PushNotebook = {
  id: string;
  title: string;
  pageCount: number;
  coverTone: string;
  manifestHash: string;
  pages: { id: string; hash: string }[];
  assets: string[];
  createdAt: string;
  editedAt: string;
  baseRevision: number;
  folderId: string | null;
};

export type BlobRef =
  | { kind: "manifest"; hash: string }
  | { kind: "page"; id: string; hash: string }
  | { kind: "asset"; hash: string };

export type PushOutcome = { status: string; revision: number; server: RemoteNotebook | null };

export type InkServer = {
  readonly url: string;
  pull: () => Promise<Result<Snapshot>>;
  putBlob: (notebookId: string, blob: BlobRef, data: Uint8Array) => Promise<Result<true>>;
  push: (notebook: PushNotebook) => Promise<Result<PushOutcome>>;
  pushFolders: (folders: readonly PushFolder[]) => Promise<Result<FolderPushOutcome[]>>;
};

export type ServerOptions = {
  fetch?: typeof fetch;
  attempts?: number;
  retryDelayMs?: number;
  now?: () => Date;
};

const blobPath = (blob: BlobRef): string => {
  switch (blob.kind) {
    case "manifest":
      return `manifest/${blob.hash}`;
    case "page":
      return `page/${blob.id.toLowerCase()}/${blob.hash}`;
    case "asset":
      return `asset/${blob.hash}`;
  }
};

const readError = async (response: Response): Promise<string> => {
  const text = await response.text();
  let detail = "";
  try {
    const parsed = errorSchema.safeParse(JSON.parse(text));
    if (parsed.success) detail = parsed.data.message ?? parsed.data.code ?? "";
  } catch {
    detail = text.slice(0, 200);
  }
  return `server answered ${String(response.status)}${detail.length > 0 ? `: ${detail}` : ""}`;
};

type CallInit = { body?: string | Uint8Array; contentType?: string; timeoutMs: number };

type Attempt = { done: true; result: Result<Response> } | { done: false; error: string };

const attemptOnce = async (doFetch: typeof fetch, method: string, address: string, init: CallInit): Promise<Attempt> => {
  const headers: Record<string, string> = { Accept: "application/json" };
  if (init.contentType !== undefined) headers["Content-Type"] = init.contentType;
  try {
    const response = await doFetch(address, {
      method,
      headers,
      ...(init.body !== undefined ? { body: init.body } : {}),
      signal: AbortSignal.timeout(init.timeoutMs),
    });
    if (response.status >= 500) return { done: false, error: await readError(response) };
    return { done: true, result: response.ok ? ok(response) : fail(await readError(response)) };
  } catch (error) {
    return { done: false, error: `${UNREACHABLE} (${messageOf(error)})` };
  }
};

export const createServer = (baseUrl: string, options: ServerOptions = {}): InkServer => {
  const url = baseUrl.replace(/\/+$/, "");
  const doFetch = options.fetch ?? fetch;
  const attempts = options.attempts ?? 5;
  const retryDelayMs = options.retryDelayMs ?? 1000;
  const now = options.now ?? ((): Date => new Date());

  const request = async (method: string, path: string, init: CallInit): Promise<Result<Response>> => {
    let lastError = UNREACHABLE;
    for (let attempt = 1; attempt <= attempts; attempt++) {
      if (attempt > 1) await Bun.sleep(retryDelayMs * 2 ** (attempt - 2));
      const outcome = await attemptOnce(doFetch, method, `${url}/api/inknotes/${path}`, init);
      if (outcome.done) return outcome.result;
      lastError = outcome.error;
    }
    return fail(lastError);
  };

  const json = async (response: Response): Promise<Result<unknown>> => {
    try {
      return ok(await response.json());
    } catch (error) {
      return fail(`unexpected answer (${messageOf(error)})`);
    }
  };

  return {
    url,
    pull: async () => {
      const response = await request("GET", "sync/pull?since=0", { timeoutMs: 60_000 });
      if (!response.ok) return response;
      const body = await json(response.data);
      if (!body.ok) return body;
      const parsed = pullSchema.safeParse(body.data);
      if (!parsed.success) return fail("unexpected answer: this does not look like the ink notebooks API");
      return ok({
        notebooks: new Map(parsed.data.data.notebooks.map((notebook) => [notebook.id.toLowerCase(), notebook])),
        deleted: new Map(parsed.data.data.deleted.map((tombstone) => [tombstone.id.toLowerCase(), tombstone])),
        folders: new Map(parsed.data.data.folders.map((folder) => [folder.id.toLowerCase(), folder])),
        deletedFolders: new Map(parsed.data.data.deletedFolders.map((tombstone) => [tombstone.id.toLowerCase(), tombstone])),
      });
    },
    putBlob: async (notebookId, blob, data) => {
      const response = await request("PUT", `${notebookId.toLowerCase()}/blobs/${blobPath(blob)}`, {
        body: data,
        contentType: "application/octet-stream",
        timeoutMs: 300_000,
      });
      return response.ok ? ok(true) : response;
    },
    push: async (notebook) => {
      const body = JSON.stringify({
        clientTime: now().toISOString(),
        notebooks: [{ ...notebook, bookmarked: false, hasCover: false, deleted: false }],
      });
      const response = await request("POST", "sync/push", { body, contentType: "application/json", timeoutMs: 60_000 });
      if (!response.ok) return response;
      const answer = await json(response.data);
      if (!answer.ok) return answer;
      const parsed = pushSchema.safeParse(answer.data);
      const first = parsed.success ? parsed.data.data.results[0] : undefined;
      if (first === undefined) return fail("unexpected answer to the push");
      return ok({ status: first.status, revision: first.revision, server: first.server ?? null });
    },
    pushFolders: async (folders) => {
      const body = JSON.stringify({
        clientTime: now().toISOString(),
        folders: folders.map((folder) => ({ ...folder, deleted: false })),
        notebooks: [],
      });
      const response = await request("POST", "sync/push", { body, contentType: "application/json", timeoutMs: 60_000 });
      if (!response.ok) return response;
      const answer = await json(response.data);
      if (!answer.ok) return answer;
      const parsed = pushSchema.safeParse(answer.data);
      if (!parsed.success || parsed.data.data.folderResults.length !== folders.length) {
        return fail("unexpected answer to the folder push: this server may not know folders yet");
      }
      return ok(parsed.data.data.folderResults.map((result) => ({ id: result.id, status: result.status, revision: result.revision, server: result.server ?? null })));
    },
  };
};
