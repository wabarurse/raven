import { z } from "zod";
import type { Result } from "../result";
import { ApiClient, encodeUriComponent, type ApiError } from "./api";

export const LAYOUT_INFINITE = "infinite";

const OptString = z.string().nullable().optional().transform((v) => v ?? null);

export const HnoteWire = z.object({
  id: z.string(),
  title: OptString,
  previewUrl: OptString,
  isPinned: z.boolean().optional().default(false),
  layout: z.string().optional().default("pages"),
  createdAt: z.string(),
  updatedAt: z.string(),
});

export type Hnote = z.infer<typeof HnoteWire>;

export function hnoteLabel(h: Hnote): string {
  return h.title ?? "untitled";
}

export function hnoteIsInfinite(h: Hnote): boolean {
  return h.layout === LAYOUT_INFINITE;
}

export const HnotePageWire = z.object({
  id: z.string(),
  hnoteId: z.string(),
  position: z.number().int(),
  previewUrl: OptString,
  drawingUrl: OptString,
  backgroundUrl: OptString,
  template: z.string().optional().default(""),
  createdAt: z.string(),
  updatedAt: z.string(),
});

export type HnotePage = z.infer<typeof HnotePageWire>;

export function pageShownUrl(p: HnotePage): string | null {
  return p.previewUrl ?? p.backgroundUrl;
}

export const LinkWire = z.object({
  id: z.string(),
  entityAType: z.string(),
  entityAId: z.string(),
  entityBType: z.string(),
  entityBId: z.string(),
  createdAt: z.string().optional().default(""),
});

export type Link = z.infer<typeof LinkWire>;

export type LinkBody = { entity_a_type: string; entity_a_id: string; entity_b_type: string; entity_b_id: string };

export function linkOther(link: Link, id: string): [string, string] {
  return link.entityAId === id ? [link.entityBType, link.entityBId] : [link.entityAType, link.entityAId];
}

const Deleted = z.object({}).passthrough();

export async function listHnotes(api: ApiClient): Promise<Result<Hnote[], ApiError>> {
  return api.fetchJson("GET", "/api/hnotes", null, z.array(HnoteWire));
}

export async function getHnote(api: ApiClient, id: string): Promise<Result<Hnote, ApiError>> {
  return api.fetchJson("GET", `/api/hnotes/${encodeUriComponent(id)}`, null, HnoteWire);
}

export async function hnotePages(api: ApiClient, id: string): Promise<Result<HnotePage[], ApiError>> {
  const r = await api.fetchJson("GET", `/api/hnotes/${encodeUriComponent(id)}/pages`, null, z.array(HnotePageWire));
  if (!r.ok) {
    return r;
  }
  return { ok: true, data: [...r.data].sort((a, b) => a.position - b.position) };
}

export async function bookmarkHnote(api: ApiClient, id: string, bookmarked: boolean): Promise<Result<Hnote, ApiError>> {
  return api.fetchJson("PATCH", `/api/hnotes/${encodeUriComponent(id)}`, JSON.stringify({ is_pinned: bookmarked }), HnoteWire);
}

export async function hnoteImage(api: ApiClient, url: string): Promise<Result<Uint8Array, ApiError>> {
  return api.download(url);
}

export async function listLinks(api: ApiClient): Promise<Result<Link[], ApiError>> {
  return api.fetchJson("GET", "/api/links", null, z.array(LinkWire));
}

export async function linksFor(api: ApiClient, kind: string, id: string): Promise<Result<Link[], ApiError>> {
  return api.fetchJson("GET", `/api/links?entity_type=${encodeUriComponent(kind)}&entity_id=${encodeUriComponent(id)}`, null, z.array(LinkWire));
}

export async function createLink(api: ApiClient, body: LinkBody): Promise<Result<Link, ApiError>> {
  return api.fetchJson("POST", "/api/links", JSON.stringify(body), LinkWire);
}

export async function deleteLink(api: ApiClient, id: string): Promise<Result<null, ApiError>> {
  const r = await api.fetchJson("DELETE", `/api/links/${encodeUriComponent(id)}`, null, Deleted);
  return r.ok ? { ok: true, data: null } : r;
}
