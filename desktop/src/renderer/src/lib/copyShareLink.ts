// The v1 (Electron) half of "Copy link" on a graph node (WAB-251): the
// clipboard is the renderer's own. The Svelte apps copy through their platform
// bridge in shared/ui/src/lib/shareLinks.ts; both build the URL with
// lib/shareLinks so they never drift.
import { toast } from 'sonner'
import { BASE_URL } from './api/client'
import { LINK_COPIED, LINK_COPY_FAILED, SUBGRAPH_NOT_PUBLIC, shareSubgraphUrl } from './shareLinks'

/**
 * Copies the link to a note's local-graph web page. A private note has no
 * page — the server answers 404 — so say so instead of copying a dead link.
 */
export async function copySubgraphLink(note: { id: string; isPublic: boolean }, base: string = BASE_URL): Promise<void> {
  if (!note.isPublic) {
    toast.error(SUBGRAPH_NOT_PUBLIC)
    return
  }
  try {
    await navigator.clipboard.writeText(shareSubgraphUrl(note.id, base))
    toast.success(LINK_COPIED)
  } catch {
    toast.error(LINK_COPY_FAILED)
  }
}
