import { describe, expect, it } from 'vitest'
import { findDeepLinkArg, isDeepLinkUrl, parseDeepLink } from './deepLink'

// WAB-179: `twozero://connected/google` must round-trip from the OAuth
// callback page to a structured message the renderer can act on, and be
// recoverable from a Windows/Linux argv.

describe('parseDeepLink', () => {
  it('parses the Google connected link', () => {
    expect(parseDeepLink('twozero://connected/google')).toEqual({ kind: 'connected', application: 'google' })
  })

  it('tolerates case, trailing slashes, whitespace and query strings', () => {
    expect(parseDeepLink(' TwoZero://Connected/Google/ ')).toEqual({ kind: 'connected', application: 'google' })
    expect(parseDeepLink('twozero://connected/google?x=1#y')).toEqual({ kind: 'connected', application: 'google' })
  })

  it('rejects other schemes, hosts and empty paths', () => {
    expect(parseDeepLink('https://connected/google')).toBeNull()
    expect(parseDeepLink('twozero://something/google')).toBeNull()
    expect(parseDeepLink('twozero://connected')).toBeNull()
    expect(parseDeepLink('twozero://connected/')).toBeNull()
    expect(parseDeepLink('')).toBeNull()
  })
})

describe('findDeepLinkArg', () => {
  it('returns the URL the OS appended to argv (Windows/Linux)', () => {
    const argv = ['/usr/bin/twozero', '--no-sandbox', 'twozero://connected/google']
    expect(findDeepLinkArg(argv)).toBe('twozero://connected/google')
  })

  it('returns null when no argument is a twozero:// URL', () => {
    expect(findDeepLinkArg(['/usr/bin/twozero', '.', 'https://example.com'])).toBeNull()
    expect(findDeepLinkArg([])).toBeNull()
  })

  it('isDeepLinkUrl only matches our scheme', () => {
    expect(isDeepLinkUrl('twozero://x')).toBe(true)
    expect(isDeepLinkUrl('TWOZERO://x')).toBe(true)
    expect(isDeepLinkUrl('twozero-blob://local/a')).toBe(false)
  })
})
