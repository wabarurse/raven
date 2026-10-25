// Framework-free handwritten-note contract: the server DTO types, the API
// fetch helper and the canvas/page constants. The PencilKit editor and the
// local-first store/sync live in mobile/v2/src/hnotes.
export type { ApiError, Hnote, HnotePage, HnotePageImage } from './types'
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
export type { SyncResult, SyncStatus } from './sync/types'
