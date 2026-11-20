export function shareNotePath(id: string): string {
  return `/share/note/${id}`;
}

export const SHARE_GRAPH_PATH = "/share/graph";

export function shareSubgraphPath(id: string): string {
  return `${SHARE_GRAPH_PATH}/${id}`;
}

function origin(base: string): string {
  return base.replace(/\/+$/, "");
}

export function shareNoteUrl(id: string, base: string): string {
  return `${origin(base)}${shareNotePath(id)}`;
}

export function shareGraphUrl(base: string): string {
  return `${origin(base)}${SHARE_GRAPH_PATH}`;
}

export function shareSubgraphUrl(id: string, base: string): string {
  return `${origin(base)}${shareSubgraphPath(id)}`;
}

export const LINK_OPEN_FAILED = "could not open the link";
export const NOTE_NOT_PUBLIC = "this note is private. make it public to open its web page.";
export const SUBGRAPH_NOT_PUBLIC = "this note is private. make it public to share its graph.";
export const LINK_COPIED = "link copied";
export const LINK_COPY_FAILED = "could not copy the link";

export type LinkToast = { kind: "success" | "error"; message: string };

function openUrl(url: string, open: (url: string) => boolean): LinkToast | null {
  return open(url) ? null : { kind: "error", message: LINK_OPEN_FAILED };
}

export function openNoteLink(id: string, isPublic: boolean, base: string, open: (url: string) => boolean): LinkToast | null {
  if (!isPublic) {
    return { kind: "error", message: NOTE_NOT_PUBLIC };
  }
  return openUrl(shareNoteUrl(id, base), open);
}

export function openGraphLink(base: string, open: (url: string) => boolean): LinkToast | null {
  return openUrl(shareGraphUrl(base), open);
}

export function copySubgraphLink(id: string, isPublic: boolean, base: string, copy: (url: string) => boolean): LinkToast | null {
  if (!isPublic) {
    return { kind: "error", message: SUBGRAPH_NOT_PUBLIC };
  }
  return copy(shareSubgraphUrl(id, base)) ? { kind: "success", message: LINK_COPIED } : { kind: "error", message: LINK_COPY_FAILED };
}
