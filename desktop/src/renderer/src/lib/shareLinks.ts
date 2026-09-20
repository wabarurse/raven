// WAB-45: every note already has a uuid, so "copy link" needs no new record —
// the link is just that uuid on the API's public origin, where the backend
// serves a read-only web view (backend/internal/share). The graph link shows
// the shape of the notes and nothing else: that page carries no titles and no
// ids, only node counts and the index pairs between them.
//
// This module is the whole contract between the two desktops and the server,
// so it stays dependency-free: v2 (Svelte + Tauri) imports it through `@v1/*`
// and copies through the Tauri clipboard, while v1 uses `lib/copyShareLink`.
// Keep the paths in step with NotePath/GraphPath in backend/internal/share.

export const shareNotePath = (id: string): string => `/share/note/${id}`
export const shareGraphPath = '/share/graph'

const origin = (base: string): string => base.replace(/\/+$/, '')

export function shareNoteUrl(id: string, base: string): string {
  return origin(base) + shareNotePath(id)
}

export function shareGraphUrl(base: string): string {
  return origin(base) + shareGraphPath
}

export const NOTE_LINK_COPIED = 'Link copied — opens a read-only view in a browser'
export const GRAPH_LINK_COPIED = 'Graph link copied — names are hidden, only the shape is shown'
export const LINK_COPY_FAILED = 'Could not copy the link'
