// WAB-45: every note already has a uuid, so its web page needs no new record —
// the link is just that uuid on the API's public origin, where the backend
// serves a read-only view (backend/internal/share), but only once the note is
// published. The graph link shows the shape of the notes and nothing else:
// that page carries no titles and no ids, only node counts and index pairs.
//
// This module is the whole contract between every app and the server, so it
// stays dependency-free: the Svelte UI (desktop v2 and mobile) imports it
// through `@v1/*` and opens through the platform bridge, while v1 uses
// `lib/openShareLink`. Keep the paths in step with NotePath/GraphPath in
// backend/internal/share.

export const shareNotePath = (id: string): string => `/share/note/${id}`
export const shareGraphPath = '/share/graph'

const origin = (base: string): string => base.replace(/\/+$/, '')

export function shareNoteUrl(id: string, base: string): string {
  return origin(base) + shareNotePath(id)
}

export function shareGraphUrl(base: string): string {
  return origin(base) + shareGraphPath
}

export const LINK_OPEN_FAILED = 'Could not open the link'
/** Shown instead of opening a note that has not been published. */
export const NOTE_NOT_PUBLIC = 'This note is private. Make it public to open its web page.'
