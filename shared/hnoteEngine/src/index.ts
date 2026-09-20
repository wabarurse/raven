export type { ApiError, Hnote, HnotePage, HnotePageImage, HnoteEngineProps } from './types'
export { HnoteEngineProvider, useEngineBaseUrl } from './context'
export { apiFetch } from './apiFetch'
export {
  AUTOSAVE_DEBOUNCE_MS,
  PAGE_ASPECT_RATIO,
  PAGE_MARGIN,
  PAGE_GAP,
  MIN_ZOOM,
  MAX_ZOOM,
  DEFAULT_IMAGE_WIDTH_FRACTION,
  COLORS,
  STROKE_WIDTHS,
} from './constants'
export {
  hnoteKeys,
  useHnotes,
  useHnote,
  useCreateHnote,
  useUpdateHnote,
  useDeleteHnote,
  useHnotePages,
  useCreateHnotePage,
  useDeleteHnotePage,
  useUploadPageDrawing,
  useImportPdf,
  useAddPageImage,
  useUpdatePageImage,
  useDeletePageImage,
} from './hooks/useHnotes'
// Sync status/trigger hooks: inert on desktop (the phone is the only writer;
// its local-first store and sync live in mobile/src/hnotes).
export { useSyncNow, useSyncStatus } from './sync/useSync'
export type { SyncResult, SyncStatus } from './sync/types'
// HnoteEngine: desktop v1's view-only notebook (the mobile editor is mobile/src/screens/HnoteScreen.svelte)
export { HnoteEngine } from './HnoteEngine'
