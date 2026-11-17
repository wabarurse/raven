// Local-first persist debounce: no network in the loop, but exportDrawing/
// exportPreview still cost a render, so don't run them on every stroke.
export const LOCAL_SAVE_DEBOUNCE_MS = 1000
/** The notebook load gate reveals the canvas anyway after this long (a bug must never leave "loading…" up forever). */
export const LOAD_GATE_TIMEOUT_MS = 4000
// 150 dpi matches what the server-side pdftoppm import used.
export const PDF_IMPORT_DPI = 150

export const PAGE_ASPECT_RATIO = 8.5 / 11
export const PAGE_MARGIN = 16
export const PAGE_GAP = 24
export const MIN_ZOOM = 0.5
export const MAX_ZOOM = 5.0

export const DEFAULT_IMAGE_WIDTH_FRACTION = 0.4

/** Per-page background templates rendered procedurally (no PNG assets), as
 * the picker offers them: (blank, grid) × (light, dark). The stored value is
 * `hnote_pages.template` on the device and the server; a dark fill is the
 * value 'dark' or any '-dark' suffix, so adding a pattern never needs a
 * migration. 'lined' is a legacy value that still renders on existing pages
 * but is not offered here (append `{ value: 'lined', label: 'lined' }` to
 * bring it back). */
export const PAGE_TEMPLATES = [
  { value: 'blank', label: 'blank light' },
  { value: 'grid', label: 'grid light' },
  { value: 'dark', label: 'blank dark' },
  { value: 'grid-dark', label: 'grid dark' },
] as const

/** Notebook layouts: a stack of US-Letter pages, or one canvas that grows
 * downward as you write. Chosen when the notebook is created; never changes. */
export const HNOTE_LAYOUTS = ['pages', 'infinite'] as const

export const COLORS = [
  { label: 'black', hex: '#000000' },
  { label: 'red', hex: '#E11D2E' },
  { label: 'blue', hex: '#1D4ED8' },
  { label: 'green', hex: '#15803D' },
]

export const STROKE_WIDTHS = [
  { label: 'thin', value: 2 },
  { label: 'medium', value: 5 },
  { label: 'thick', value: 10 },
]
