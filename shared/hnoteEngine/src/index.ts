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
// Sync status/trigger hooks: Metro resolves useSync.native.ts (real, local-
// first); Vite resolves useSync.ts (inert desktop stub). The scheduler is NOT
// exported here — it imports react-native, so mobile installs it via
// '@hnote-engine/sync/scheduler' directly.
export { useSyncNow, useSyncStatus } from './sync/useSync'
export type { SyncResult, SyncStatus } from './sync/types'
// HnoteEngine: Metro resolves to HnoteEngine.native.tsx (mobile), Vite resolves to HnoteEngine.tsx (desktop)
export { HnoteEngine } from './HnoteEngine'
