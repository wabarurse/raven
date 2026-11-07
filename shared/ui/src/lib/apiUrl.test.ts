import { afterEach, describe, expect, it, vi } from 'vitest'
import { isLoopbackUrl, LOCAL_API_URL, loopbackBuildWarning, PROD_API_URL, resolveApiUrl } from './apiUrl'

// Regression: the desktop used to bake http://localhost:8080 into any build made
// without desktop/.env (a fresh checkout has none), so the installed app pointed
// at nothing and never synced. A build with no env now talks to production.
describe('resolveApiUrl', () => {
  it('defaults to production when nothing is set (the shipped-app case)', () => {
    expect(resolveApiUrl({})).toBe(PROD_API_URL)
    expect(resolveApiUrl({ VITE_API_URL: '', IS_DEV: '' })).toBe(PROD_API_URL)
    expect(resolveApiUrl({ VITE_API_URL: '   ' })).toBe(PROD_API_URL)
    expect(resolveApiUrl({})).not.toMatch(/localhost/)
  })

  it('uses the local backend only when IS_DEV is exactly "true"', () => {
    expect(resolveApiUrl({ IS_DEV: 'true' })).toBe(LOCAL_API_URL)
    expect(resolveApiUrl({ IS_DEV: '1' })).toBe(PROD_API_URL)
    expect(resolveApiUrl({ IS_DEV: 'false' })).toBe(PROD_API_URL)
  })

  it('an explicit VITE_API_URL wins over everything', () => {
    expect(resolveApiUrl({ VITE_API_URL: 'https://notes.example.com' })).toBe('https://notes.example.com')
    expect(resolveApiUrl({ VITE_API_URL: 'http://192.168.1.20:8080', IS_DEV: 'true' })).toBe('http://192.168.1.20:8080')
  })

  it('the production URL is the one mobile has always shipped with', () => {
    expect(PROD_API_URL).toBe('https://twozero-api.wq0x2e82a.com')
  })
})

describe('loopback detection for the release-build warning', () => {
  it('flags localhost, 127.0.0.1 and ::1 (and garbage), not real hosts', () => {
    expect(isLoopbackUrl('http://localhost:8080')).toBe(true)
    expect(isLoopbackUrl('http://127.0.0.1:4321')).toBe(true)
    expect(isLoopbackUrl('http://[::1]:8080')).toBe(true)
    expect(isLoopbackUrl('nonsense')).toBe(true)
    expect(isLoopbackUrl(PROD_API_URL)).toBe(false)
    expect(isLoopbackUrl('http://192.168.1.20:8080')).toBe(false)
  })

  it('the warning names the app, the URL and how to fix it', () => {
    const text = loopbackBuildWarning('http://localhost:8080', 'desktop')
    expect(text).toContain('desktop')
    expect(text).toContain('http://localhost:8080')
    expect(text).toContain('LOOPBACK')
    expect(text).toContain(PROD_API_URL)
  })
})

describe('config.ts BUILD_API_URL', () => {
  afterEach(() => { vi.unstubAllEnvs(); vi.resetModules() })

  it('falls back to production, never localhost, when no VITE_API_URL is baked in', async () => {
    vi.stubEnv('VITE_API_URL', '')
    vi.resetModules()
    const { BUILD_API_URL } = await import('./config')
    expect(BUILD_API_URL).toBe(PROD_API_URL)
  })

  it('keeps the baked VITE_API_URL when there is one', async () => {
    vi.stubEnv('VITE_API_URL', 'http://127.0.0.1:4321')
    vi.resetModules()
    const { BUILD_API_URL } = await import('./config')
    expect(BUILD_API_URL).toBe('http://127.0.0.1:4321')
  })
})
