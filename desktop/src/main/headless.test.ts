import { describe, expect, it } from 'vitest'
import { resolveHeadless } from './headless'

// WAB-178: the app must not appear on screen while an automation harness
// (Playwright's `_electron`) drives it, but a human launch is unaffected and
// TWOZERO_HEADLESS overrides the auto-detection in either direction.

const noSwitch = () => false
const playwright = (name: string) => name === 'remote-debugging-port'

describe('resolveHeadless', () => {
  it('is off for a normal launch (no env, no debugging switch)', () => {
    expect(resolveHeadless({}, noSwitch)).toBe(false)
  })

  it('turns on when Electron was started with a remote-debugging switch (Playwright)', () => {
    expect(resolveHeadless({}, playwright)).toBe(true)
    expect(resolveHeadless({}, (n) => n === 'remote-debugging-pipe')).toBe(true)
  })

  it.each(['1', 'true', 'TRUE', 'yes', 'on'])('TWOZERO_HEADLESS=%s forces headless', (v) => {
    expect(resolveHeadless({ TWOZERO_HEADLESS: v }, noSwitch)).toBe(true)
  })

  it.each(['0', 'false', 'no', 'off', ''])('TWOZERO_HEADLESS=%j forces a visible window even under Playwright', (v) => {
    expect(resolveHeadless({ TWOZERO_HEADLESS: v }, playwright)).toBe(false)
  })

  it('ignores surrounding whitespace in the override', () => {
    expect(resolveHeadless({ TWOZERO_HEADLESS: ' 1 ' }, noSwitch)).toBe(true)
  })
})
