// Interface zoom for the desktop app (⌘= / ⌘- / ⌘0): one CSS `zoom` on the
// root element (`html { zoom: var(--ui-zoom) }` in desktop/v2's app.css), so
// every pane — ribbon, explorer, tab strip, editor, popovers — scales together
// like a browser's page zoom. The level is kept per device in localStorage;
// 100% leaves no trace. No Svelte state: the DOM is the only reader.
import { readString, removeKey, writeString } from './storage'

const KEY = 'twozero.uiZoom'
const PROPERTY = '--ui-zoom'
/** Browser-like steps; 1 is the designed size. */
export const ZOOM_LEVELS: readonly number[] = [0.7, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2]
export const DEFAULT_ZOOM = 1

export type ZoomAction = 'in' | 'out' | 'reset'

let level = DEFAULT_ZOOM

export function currentZoom(): number {
  return level
}

/** The level one step in / out from `from` (clamped at the ends), or the default. */
export function nextZoom(from: number, action: ZoomAction): number {
  if (action === 'reset') return DEFAULT_ZOOM
  if (action === 'in') return ZOOM_LEVELS.find((l) => l > from + 1e-6) ?? ZOOM_LEVELS[ZOOM_LEVELS.length - 1]
  return [...ZOOM_LEVELS].reverse().find((l) => l < from - 1e-6) ?? ZOOM_LEVELS[0]
}

/** Apply (and remember) a level; anything outside the step range is clamped to it. */
export function setZoom(value: number, root: HTMLElement = document.documentElement): number {
  const min = ZOOM_LEVELS[0], max = ZOOM_LEVELS[ZOOM_LEVELS.length - 1]
  level = Number.isFinite(value) && value > 0 ? Math.min(max, Math.max(min, value)) : DEFAULT_ZOOM
  if (level === DEFAULT_ZOOM) { root.style.removeProperty(PROPERTY); removeKey(KEY) }
  else { root.style.setProperty(PROPERTY, String(level)); writeString(KEY, String(level)) }
  return level
}

export function applyZoomAction(action: ZoomAction, root?: HTMLElement): number {
  return setZoom(nextZoom(level, action), root)
}

/** At startup: the level saved on this device, or the default. */
export function restoreZoom(root?: HTMLElement): number {
  return setZoom(Number(readString(KEY) ?? DEFAULT_ZOOM), root)
}

/**
 * ⌘= / ⌘+ (shifted or numpad) → in; ⌘- → out; ⌘0 → reset. Ctrl stands in for
 * ⌘ off macOS. ⌥ combinations are left alone (they type characters).
 */
export function zoomKeyAction(e: KeyboardEvent): ZoomAction | null {
  if (!(e.metaKey || e.ctrlKey) || e.altKey) return null
  if (e.key === '=' || e.key === '+' || e.code === 'Equal' || e.code === 'NumpadAdd') return 'in'
  if (e.key === '-' || e.key === '_' || e.code === 'Minus' || e.code === 'NumpadSubtract') return 'out'
  if (e.key === '0' || e.code === 'Digit0' || e.code === 'Numpad0') return 'reset'
  return null
}
