// Copy a read-only web link (WAB-45). The paths and the wording come from the
// dependency-free `@v1/lib/shareLinks`, so every app copies exactly the same
// URL and says the same thing; only the clipboard differs — v1 (Electron) has
// `navigator.clipboard`, this one goes through the platform bridge. Same split
// as lib/exportNotePdf.ts.
import {
  GRAPH_LINK_COPIED,
  LINK_COPY_FAILED,
  NOTE_LINK_COPIED,
  shareGraphUrl,
  shareNoteUrl,
} from '@v1/lib/shareLinks'
import { apiBaseUrl } from './config'
import { platform } from './platform'
import { toast } from './toast.svelte'

export { shareGraphPath, shareGraphUrl, shareNotePath, shareNoteUrl } from '@v1/lib/shareLinks'

async function copy(url: string, message: string): Promise<void> {
  try {
    await platform().copyText(url)
    toast.success(message)
  } catch {
    toast.error(LINK_COPY_FAILED)
  }
}

/** Copies a note's public read-only link. The server chosen in Settings wins. */
export function copyNoteLink(id: string, base: string = apiBaseUrl()): Promise<void> {
  return copy(shareNoteUrl(id, base), NOTE_LINK_COPIED)
}

/** Copies the graph link. The shared page hides every note name. */
export function copyGraphLink(base: string = apiBaseUrl()): Promise<void> {
  return copy(shareGraphUrl(base), GRAPH_LINK_COPIED)
}
