// The v1 (Electron) half of "Open in browser": `window.open` is handed to the
// system browser by the main process's window-open handler. The Svelte apps do
// the same through their platform bridge in shared/ui/src/lib/shareLinks.ts;
// both build the URL with lib/shareLinks so they never drift.
import { toast } from 'sonner'
import { BASE_URL } from './api/client'
import { LINK_OPEN_FAILED, NOTE_NOT_PUBLIC, shareGraphUrl, shareNoteUrl } from './shareLinks'

function openUrl(url: string): void {
  try {
    window.open(url, '_blank', 'noopener')
  } catch {
    toast.error(LINK_OPEN_FAILED)
  }
}

/**
 * Opens a note's read-only web page. A private note has no page — the server
 * answers 404 — so say so instead of opening a dead tab.
 */
export function openNoteLink(note: { id: string; isPublic: boolean }, base: string = BASE_URL): void {
  if (!note.isPublic) {
    toast.error(NOTE_NOT_PUBLIC)
    return
  }
  openUrl(shareNoteUrl(note.id, base))
}

/** Opens the graph page. Every note name is hidden there. */
export function openGraphLink(base: string = BASE_URL): void {
  openUrl(shareGraphUrl(base))
}
