// Handwritten notes, in the exact DTO shapes the server API uses — the local
// repo returns these with file:// URLs in the url fields, so the native canvas
// consumes them unchanged. `Hnote` matches shared/ui's list type.
export type { Hnote, HnoteLayout } from '@ui/lib/data.svelte'

export type HnotePageImage = {
  id: string
  x: number
  y: number
  width: number
  height: number
  rotation: number
  url: string
  createdAt: string
  updatedAt: string
}

export type HnotePage = {
  id: string
  hnoteId: string
  position: number
  drawingUrl: string | null
  previewUrl: string | null
  backgroundUrl: string | null
  /** Page template rendered procedurally behind the canvas: 'blank' | 'grid'
   * (light fill), 'dark' | 'grid-dark' (dark fill), plus legacy 'lined'.
   * Ignored when backgroundUrl (PDF import) is set. */
  template: string
  images: HnotePageImage[]
  createdAt: string
  updatedAt: string
}

export type SyncStatus = {
  /** ISO timestamp of the last successful push, or null if never pushed. */
  lastPushAt: string | null
  /** Rows with unpushed changes (hnotes + pages + images + tombstones). */
  pendingChanges: number
  /** True while a push is in flight. */
  syncing: boolean
}

export type SyncResult =
  | { pushed: true; serverTime: string }
  | { pushed: false; reason: 'nothing-dirty' | 'already-running' }
