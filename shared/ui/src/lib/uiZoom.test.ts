import { beforeEach, describe, expect, it } from 'vitest'
import { DEFAULT_ZOOM, ZOOM_LEVELS, applyZoomAction, currentZoom, nextZoom, restoreZoom, setZoom, zoomKeyAction } from './uiZoom'

const root = () => document.documentElement
const applied = () => root().style.getPropertyValue('--ui-zoom')
const key = (init: KeyboardEventInit) => new KeyboardEvent('keydown', init)

beforeEach(() => { localStorage.clear(); setZoom(DEFAULT_ZOOM) })

describe('nextZoom', () => {
  it('steps through the browser-like levels and stops at the ends', () => {
    expect(nextZoom(1, 'in')).toBe(1.1)
    expect(nextZoom(1.1, 'in')).toBe(1.25)
    expect(nextZoom(1, 'out')).toBe(0.9)
    expect(nextZoom(ZOOM_LEVELS[ZOOM_LEVELS.length - 1], 'in')).toBe(2)
    expect(nextZoom(ZOOM_LEVELS[0], 'out')).toBe(0.7)
    expect(nextZoom(1.75, 'reset')).toBe(1)
  })

  it('snaps an off-grid level to the next step', () => {
    expect(nextZoom(1.05, 'in')).toBe(1.1)
    expect(nextZoom(1.05, 'out')).toBe(1)
  })
})

describe('setZoom / restoreZoom', () => {
  it('writes the root variable and remembers the level; 100% leaves nothing behind', () => {
    expect(applyZoomAction('in')).toBe(1.1)
    expect(applied()).toBe('1.1')
    expect(localStorage.getItem('twozero.uiZoom')).toBe('1.1')
    expect(currentZoom()).toBe(1.1)
    applyZoomAction('reset')
    expect(applied()).toBe('')
    expect(localStorage.getItem('twozero.uiZoom')).toBeNull()
  })

  it('restores the saved level at startup and clamps or ignores a bad one', () => {
    localStorage.setItem('twozero.uiZoom', '1.5')
    expect(restoreZoom()).toBe(1.5)
    expect(applied()).toBe('1.5')
    localStorage.setItem('twozero.uiZoom', '9')
    expect(restoreZoom()).toBe(2)
    localStorage.setItem('twozero.uiZoom', 'big')
    expect(restoreZoom()).toBe(1)
    localStorage.removeItem('twozero.uiZoom')
    expect(restoreZoom()).toBe(1)
    expect(applied()).toBe('')
  })
})

describe('zoomKeyAction', () => {
  it('reads ⌘= / ⌘+ / ⌘- / ⌘0 and their numpad and Ctrl forms', () => {
    expect(zoomKeyAction(key({ key: '=', code: 'Equal', metaKey: true }))).toBe('in')
    expect(zoomKeyAction(key({ key: '+', code: 'Equal', metaKey: true, shiftKey: true }))).toBe('in')
    expect(zoomKeyAction(key({ key: '+', code: 'NumpadAdd', ctrlKey: true }))).toBe('in')
    expect(zoomKeyAction(key({ key: '-', code: 'Minus', metaKey: true }))).toBe('out')
    expect(zoomKeyAction(key({ key: '-', code: 'NumpadSubtract', metaKey: true }))).toBe('out')
    expect(zoomKeyAction(key({ key: '0', code: 'Digit0', metaKey: true }))).toBe('reset')
  })

  it('ignores the keys without a modifier, with ⌥, and other ⌘ keys', () => {
    expect(zoomKeyAction(key({ key: '=', code: 'Equal' }))).toBeNull()
    expect(zoomKeyAction(key({ key: '≠', code: 'Equal', metaKey: true, altKey: true }))).toBeNull()
    expect(zoomKeyAction(key({ key: 'k', code: 'KeyK', metaKey: true }))).toBeNull()
  })
})
