// "Open in browser" (WAB-45): the note's read-only web page, or the graph's.
//
// Every note already has a uuid, so its web page needs no new record — the
// link is just that uuid on the API's public origin, where the backend serves
// a read-only view (backend/internal/share), but only once the note is
// published. The graph link shows the shape of the notes and nothing else:
// that page carries no titles and no ids, only node counts and index pairs.
// A subgraph link (WAB-251, "Copy link" on a graph node) is the local graph
// around one published note: public notes are named there, nothing else is.
//
// The paths and the wording below are the whole contract between the apps and
// the server — keep them in step with NotePath/GraphPath in backend/internal/
// share. Only the door to the system browser is platform-specific: the bridge
// is Tauri's opener on the desktop and Capacitor's on the phone. Same split as
// lib/exportNotePdf.ts.
import { apiBaseUrl } from './config'
import { platform } from './platform'
import { toast } from './toast.svelte'

export const shareNotePath = (id: string): string => `/share/note/${id}`
export const shareGraphPath = '/share/graph'
export const shareSubgraphPath = (id: string): string => `${shareGraphPath}/${id}`

const origin = (base: string): string => base.replace(/\/+$/, '')

export function shareNoteUrl(id: string, base: string): string {
  return origin(base) + shareNotePath(id)
}

export function shareGraphUrl(base: string): string {
  return origin(base) + shareGraphPath
}

export function shareSubgraphUrl(id: string, base: string): string {
  return origin(base) + shareSubgraphPath(id)
}

export const LINK_OPEN_FAILED = 'could not open the link'
/** Shown instead of opening a note that has not been published. */
export const NOTE_NOT_PUBLIC = 'this note is private. make it public to open its web page.'
/** Shown instead of copying a subgraph link for a note that has not been published. */
export const SUBGRAPH_NOT_PUBLIC = 'this note is private. make it public to share its graph.'
export const LINK_COPIED = 'link copied'
export const LINK_COPY_FAILED = 'could not copy the link'

async function openUrl(url: string): Promise<void> {
  try {
    await platform().openExternal(url)
  } catch {
    toast.error(LINK_OPEN_FAILED)
  }
}

/**
 * Opens a note's read-only web page in the system browser. The server chosen in
 * Settings is the host. A private note has no page — the server answers 404 —
 * so say so instead of opening a dead tab.
 */
export async function openNoteLink(
  note: { id: string; isPublic: boolean },
  base: string = apiBaseUrl(),
): Promise<void> {
  if (!note.isPublic) {
    toast.error(NOTE_NOT_PUBLIC)
    return
  }
  await openUrl(shareNoteUrl(note.id, base))
}

/** Opens the graph page. Every note name is hidden there. */
export function openGraphLink(base: string = apiBaseUrl()): Promise<void> {
  return openUrl(shareGraphUrl(base))
}

/**
 * "Copy link" on a graph node (WAB-251): puts the link to the note's local-graph
 * web page on the clipboard. A private note has no page — the server answers
 * 404 — so say so instead of copying a dead link.
 */
export async function copySubgraphLink(
  note: { id: string; isPublic: boolean },
  base: string = apiBaseUrl(),
): Promise<void> {
  if (!note.isPublic) {
    toast.error(SUBGRAPH_NOT_PUBLIC)
    return
  }
  try {
    await platform().copyText(shareSubgraphUrl(note.id, base))
    toast.success(LINK_COPIED)
  } catch {
    toast.error(LINK_COPY_FAILED)
  }
}
