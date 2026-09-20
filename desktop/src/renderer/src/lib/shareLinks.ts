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

// The graph link shows the shape of the notes and nothing else: the page the
// backend serves carries no titles and no ids, only node counts and the index
// pairs between them. Keep in step with GraphPath in backend/internal/share.
export const shareGraphPath = '/share/graph'

export function shareGraphUrl(base: string = BASE_URL): string {
  return base.replace(/\/+$/, '') + shareGraphPath
}

async function copy(url: string, message: string): Promise<void> {
  try {
    await navigator.clipboard.writeText(url)
    toast.success(message)
  } catch {
    toast.error('Could not copy the link')
  }
}

/** Copies a note's public read-only link and reports the result to the user. */
export function copyNoteLink(id: string, base: string = BASE_URL): Promise<void> {
  return copy(shareNoteUrl(id, base), 'Link copied — opens a read-only view in a browser')
}

/** Copies the graph link. The shared page hides every note name. */
export function copyGraphLink(base: string = BASE_URL): Promise<void> {
  return copy(shareGraphUrl(base), 'Graph link copied — names are hidden, only the shape is shown')
}
