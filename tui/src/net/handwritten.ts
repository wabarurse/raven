import { z } from "zod";
import { err, ok, type Result } from "../result";
import { encodeUriComponent, type ApiClient, type ApiError } from "./api";
import { getHnote, hnotePages, listHnotes, type Hnote, type HnotePage } from "./remote";

const InkNotebookWire = z.object({
  id: z.string(),
  title: z.string().nullable().optional().transform((v) => (v === undefined || v === null || v.trim() === "" ? null : v)),
  bookmarked: z.boolean().optional().default(false),
  pageCount: z.number().int().optional().default(1),
  hasCover: z.boolean().optional().default(false),
  folderId: z.string().nullable().optional().default(null),
  createdAt: z.string(),
  editedAt: z.string(),
});

const InkFolderWire = z.object({ id: z.string(), parentId: z.string().nullable().optional().default(null), name: z.string() });

type InkNotebook = z.infer<typeof InkNotebookWire>;

const InkSnapshotWire = z.object({ notebooks: z.array(InkNotebookWire).optional().default([]), folders: z.array(InkFolderWire).optional().default([]) });

type InkFolder = z.infer<typeof InkFolderWire>;

export const INK_VIEW_ONLY = "ink notebooks are bookmarked on the ipad (ravenink)";

const inkIds = new WeakMap<ApiClient, Map<string, InkNotebook>>();
const inkFolders = new WeakMap<ApiClient, Map<string, InkFolder>>();

function knownFolders(api: ApiClient): Map<string, InkFolder> {
  let m = inkFolders.get(api);
  if (m === undefined) {
    m = new Map();
    inkFolders.set(api, m);
  }
  return m;
}

function known(api: ApiClient): Map<string, InkNotebook> {
  let m = inkIds.get(api);
  if (m === undefined) {
    m = new Map();
    inkIds.set(api, m);
  }
  return m;
}

export function isInkNotebook(api: ApiClient, id: string): boolean {
  return known(api).has(id);
}

function coverUrl(api: ApiClient, n: InkNotebook): string | null {
  return n.hasCover ? `${api.base()}/api/inknotes/${encodeUriComponent(n.id)}/blobs/cover` : null;
}

const FOLDER_SEPARATOR = " / ";
const MAX_FOLDER_DEPTH = 32;

function folderPath(folders: Map<string, InkFolder>, folderId: string | null): string[] {
  const names: string[] = [];
  let at = folderId === null ? undefined : folders.get(folderId);
  while (at !== undefined && names.length < MAX_FOLDER_DEPTH) {
    names.unshift(at.name);
    at = at.parentId === null ? undefined : folders.get(at.parentId);
  }
  return names;
}

function titleInFolder(folders: Map<string, InkFolder>, n: InkNotebook): string | null {
  const path = folderPath(folders, n.folderId);
  if (path.length === 0) {
    return n.title;
  }
  return [...path, n.title ?? "untitled"].join(FOLDER_SEPARATOR);
}

function asHnote(api: ApiClient, n: InkNotebook, folders: Map<string, InkFolder>): Hnote {
  return { id: n.id, title: titleInFolder(folders, n), previewUrl: coverUrl(api, n), isPinned: n.bookmarked, layout: "pages", createdAt: n.createdAt, updatedAt: n.editedAt };
}

function routeMissing(e: ApiError): boolean {
  return (e.t === "status" && e.status === 404) || (e.t === "api" && e.status === 404);
}

export async function listHandwritten(api: ApiClient): Promise<Result<Hnote[], ApiError>> {
  const ink = await api.fetchJson("GET", "/api/inknotes/sync/snapshot", null, InkSnapshotWire);
  if (!ink.ok) {
    known(api).clear();
    knownFolders(api).clear();
    return routeMissing(ink.error) ? listHnotes(api) : ink;
  }
  const notebooks = ink.data.notebooks;
  const ids = known(api);
  ids.clear();
  for (const n of notebooks) {
    ids.set(n.id, n);
  }
  const folders = knownFolders(api);
  folders.clear();
  for (const f of ink.data.folders) {
    folders.set(f.id, f);
  }
  const listed = notebooks.map((n) => asHnote(api, n, folders));
  const old = await listHnotes(api);
  const rest = old.ok ? old.data.filter((h) => !ids.has(h.id)) : [];
  return ok([...listed, ...rest].sort((a, b) => Number(b.isPinned) - Number(a.isPinned) || (a.createdAt < b.createdAt ? 1 : a.createdAt > b.createdAt ? -1 : 0)));
}

export async function getHandwritten(api: ApiClient, id: string): Promise<Result<Hnote, ApiError>> {
  const n = known(api).get(id);
  return n === undefined ? getHnote(api, id) : ok(asHnote(api, n, knownFolders(api)));
}

export async function handwrittenPages(api: ApiClient, id: string): Promise<Result<HnotePage[], ApiError>> {
  const n = known(api).get(id);
  if (n === undefined) {
    return hnotePages(api, id);
  }
  const page: HnotePage = {
    id: n.id,
    hnoteId: n.id,
    position: 0,
    previewUrl: coverUrl(api, n),
    drawingUrl: null,
    backgroundUrl: null,
    template: "",
    createdAt: n.createdAt,
    updatedAt: n.editedAt,
  };
  return ok([page]);
}

export function inkBookmarkRefused(): Result<never, ApiError> {
  return err({ t: "api", status: 400, code: "VIEW_ONLY", message: INK_VIEW_ONLY });
}
