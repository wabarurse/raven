export const AUTOSAVE_DEBOUNCE_MS = 1500
// Local-first persist debounce: no network in the loop, but exportDrawing/
// exportPreview still cost a render, so don't run them on every stroke.
export const LOCAL_SAVE_DEBOUNCE_MS = 1000
// 150 dpi matches what the server-side pdftoppm import used.
export const PDF_IMPORT_DPI = 150

export const PAGE_ASPECT_RATIO = 8.5 / 11
export const PAGE_MARGIN = 16
export const PAGE_GAP = 24
export const MIN_ZOOM = 0.5
export const MAX_ZOOM = 5.0

export const DEFAULT_IMAGE_WIDTH_FRACTION = 0.4

/** Per-page background templates rendered procedurally (no PNG assets). */
export const PAGE_TEMPLATES = [
  { value: 'blank', label: 'Blank White' },
  { value: 'dark', label: 'Blank Dark' },
  { value: 'grid', label: 'Grid' },
  { value: 'lined', label: 'Lined' },
] as const

export const COLORS = [
  { label: 'Black', hex: '#000000' },
  { label: 'Red', hex: '#E11D2E' },
  { label: 'Blue', hex: '#1D4ED8' },
  { label: 'Green', hex: '#15803D' },
]

export const STROKE_WIDTHS = [
  { label: 'Thin', value: 2 },
  { label: 'Medium', value: 5 },
  { label: 'Thick', value: 10 },
]
