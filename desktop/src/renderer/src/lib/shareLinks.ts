import { toast } from 'sonner'
import { BASE_URL } from './api/client'

// WAB-45: every note already has a uuid, so "copy link" needs no new record —
// the link is just that uuid on the API's public origin, where the backend
// serves a read-only web view of the note (backend/internal/share). Keep this
// path in step with NotePath in backend/internal/share/page.go.
export const shareNotePath = (id: string): string => `/share/note/${id}`

export function shareNoteUrl(id: string, base: string = BASE_URL): string {
  return base.replace(/\/+$/, '') + shareNotePath(id)
}

/** Copies a note's public read-only link and reports the result to the user. */
export async function copyNoteLink(id: string, base: string = BASE_URL): Promise<void> {
  try {
    await navigator.clipboard.writeText(shareNoteUrl(id, base))
    toast.success('Link copied — opens a read-only view in a browser')
  } catch {
    toast.error('Could not copy the link')
  }
}
