import type { Hnote, HnotePage } from "../../net/remote";
import type { Rect } from "../../view/buffer";
import type { Answer, RemoteError } from "../remote/types";

export const PREVIEW_SOURCE = "hnote:";
export const BACKGROUND_MARK = "|bg=";
export const STALE_MS = 30_000;
export const REFRESH_MS = 15_000;

export type Preview = { t: "loading" } | { t: "ready"; path: string } | { t: "failed"; why: string };

export type Zoom = { t: "width" } | { t: "page" } | { t: "scale"; scale: number };

export type PaneHit = { t: "tryAgain" } | { t: "retry"; page: string };

export type Pane = {
  id: string;
  scroll: number;
  nextRefresh: number | null;
  detailLoading: boolean;
  pagesLoading: boolean;
  hits: [Rect, PaneHit][];
  zoom: Zoom;
};

export function newPane(id: string): Pane {
  return { id, scroll: 0, nextRefresh: null, detailLoading: false, pagesLoading: false, hits: [], zoom: { t: "width" } };
}

export class HnotesState {
  list: Hnote[] | null = null;
  error: RemoteError | null = null;
  loading = false;
  loadedAt: number | null = null;
  details = new Map<string, Hnote>();
  pages = new Map<string, Answer<HnotePage[]>>();
  previews = new Map<string, Preview>();
  attempts = new Map<string, number>();
  pane: Pane | null = null;
  quickLook: string | null = null;

  listed(): Hnote[] {
    return this.list ?? [];
  }

  loaded(): boolean {
    return this.list !== null;
  }

  find(id: string): Hnote | null {
    return this.details.get(id) ?? this.listed().find((h) => h.id === id) ?? null;
  }
}
