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
  createdAt: z.string(),
  editedAt: z.string(),
});

type InkNotebook = z.infer<typeof InkNotebookWire>;

const InkSnapshotWire = z.object({ notebooks: z.array(InkNotebookWire).optional().default([]) });

export const INK_VIEW_ONLY = "ink notebooks are bookmarked on the ipad (ravenink)";

const inkIds = new WeakMap<ApiClient, Map<string, InkNotebook>>();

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

function asHnote(api: ApiClient, n: InkNotebook): Hnote {
  return { id: n.id, title: n.title, previewUrl: coverUrl(api, n), isPinned: n.bookmarked, layout: "pages", createdAt: n.createdAt, updatedAt: n.editedAt };
}

function routeMissing(e: ApiError): boolean {
  return (e.t === "status" && e.status === 404) || (e.t === "api" && e.status === 404);
}

export async function listHandwritten(api: ApiClient): Promise<Result<Hnote[], ApiError>> {
  const ink = await api.fetchJson("GET", "/api/inknotes/sync/snapshot", null, InkSnapshotWire);
  if (!ink.ok) {
    known(api).clear();
    return routeMissing(ink.error) ? listHnotes(api) : ink;
  }
  const notebooks = ink.data.notebooks;
  const ids = known(api);
  ids.clear();
  for (const n of notebooks) {
    ids.set(n.id, n);
  }
  const listed = notebooks.map((n) => asHnote(api, n));
  const old = await listHnotes(api);
  const rest = old.ok ? old.data.filter((h) => !ids.has(h.id)) : [];
  return ok([...listed, ...rest].sort((a, b) => Number(b.isPinned) - Number(a.isPinned) || (a.createdAt < b.createdAt ? 1 : a.createdAt > b.createdAt ? -1 : 0)));
}

export async function getHandwritten(api: ApiClient, id: string): Promise<Result<Hnote, ApiError>> {
  const n = known(api).get(id);
  return n === undefined ? getHnote(api, id) : ok(asHnote(api, n));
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
