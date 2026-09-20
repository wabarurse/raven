// The v1 (Electron) half of "copy link": the browser clipboard and sonner.
// v2 does the same through its Tauri bridge in desktop/v2/src/lib/shareLinks.ts;
// both build the URL and the message with lib/shareLinks so they never drift.
import { toast } from 'sonner'
import { BASE_URL } from './api/client'
import {
  GRAPH_LINK_COPIED,
  LINK_COPY_FAILED,
  NOTE_LINK_COPIED,
  shareGraphUrl,
  shareNoteUrl,
} from './shareLinks'

async function copy(url: string, message: string): Promise<void> {
  try {
    await navigator.clipboard.writeText(url)
    toast.success(message)
  } catch {
    toast.error(LINK_COPY_FAILED)
  }
}

/** Copies a note's public read-only link and reports the result to the user. */
export function copyNoteLink(id: string, base: string = BASE_URL): Promise<void> {
  return copy(shareNoteUrl(id, base), NOTE_LINK_COPIED)
}

/** Copies the graph link. The shared page hides every note name. */
export function copyGraphLink(base: string = BASE_URL): Promise<void> {
  return copy(shareGraphUrl(base), GRAPH_LINK_COPIED)
}
