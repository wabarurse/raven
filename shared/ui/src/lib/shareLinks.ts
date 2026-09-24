// "Open in browser" (WAB-45): the note's read-only web page, or the graph's.
// The paths and the wording come from the dependency-free `@v1/lib/shareLinks`
// so every app opens exactly the same URL; only the door to the system browser
// differs — v1 (Electron) uses `window.open`, this one the platform bridge,
// which is Tauri's opener on the desktop and Capacitor's on the phone. Same
// split as lib/exportNotePdf.ts.
import { LINK_COPIED, LINK_COPY_FAILED, LINK_OPEN_FAILED, NOTE_NOT_PUBLIC, SUBGRAPH_NOT_PUBLIC, shareGraphUrl, shareNoteUrl, shareSubgraphUrl } from '@v1/lib/shareLinks'
import { apiBaseUrl } from './config'
import { platform } from './platform'
import { toast } from './toast.svelte'

export { shareGraphPath, shareGraphUrl, shareNotePath, shareNoteUrl, shareSubgraphPath, shareSubgraphUrl } from '@v1/lib/shareLinks'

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
