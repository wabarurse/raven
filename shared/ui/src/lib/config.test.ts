import { beforeEach, describe, expect, it } from 'vitest'
import { authHeaders, authHeadersFor, getApiToken } from '@notes-engine/apiFetch'
import { apiBaseUrl, apiBaseUrlPinned, apiToken, BUILD_API_URL, parseServerUrl, saveApiToken, saveServerUrl, setApiBaseUrl } from './config'

describe('server address', () => {
  beforeEach(() => localStorage.clear())

  it('uses the build default when nothing is saved', () => {
    setApiBaseUrl(null)
    expect(apiBaseUrl()).toBe(BUILD_API_URL)
  })

  it('a saved per-device server wins over the build default', () => {
    saveServerUrl('https://notes.example.com')
    setApiBaseUrl(undefined)
    expect(apiBaseUrl()).toBe('https://notes.example.com')
    saveServerUrl(null)
    setApiBaseUrl(undefined)
    expect(apiBaseUrl()).toBe(BUILD_API_URL)
  })

  it('an automated run pins the address above everything', () => {
    saveServerUrl('https://notes.example.com')
    setApiBaseUrl('http://127.0.0.1:4000')
    expect(apiBaseUrl()).toBe('http://127.0.0.1:4000')
    expect(apiBaseUrlPinned()).toBe(true)
  })

  it('normalises typed addresses to an origin and rejects others', () => {
    expect(parseServerUrl(' https://api.example.com/some/path ')).toBe('https://api.example.com')
    expect(() => parseServerUrl('ftp://x')).toThrow(/http/)
    expect(() => parseServerUrl('not a url')).toThrow()
  })
})

describe('api token', () => {
  beforeEach(() => { localStorage.clear(); saveApiToken(null) })

  it('is empty by default and sends no header', () => {
    setApiBaseUrl(null)
    expect(apiToken()).toBe('')
    expect(getApiToken()).toBe('')
    expect(authHeaders()).toEqual({})
  })

  it('a saved token is stored per device and handed to the engine at once', () => {
    saveApiToken('  s3cret  ')
    expect(localStorage.getItem('twozero.apiToken')).toBe('s3cret')
    expect(apiToken()).toBe('s3cret')
    expect(authHeaders()).toEqual({ Authorization: 'Bearer s3cret' })
    saveApiToken('')
    expect(localStorage.getItem('twozero.apiToken')).toBeNull()
    expect(authHeaders()).toEqual({})
  })

  it('startup loads the stored token, with and without a pinned address', () => {
    localStorage.setItem('twozero.apiToken', 'from-storage')
    setApiBaseUrl(null)
    expect(getApiToken()).toBe('from-storage')
    saveApiToken(null)
    localStorage.setItem('twozero.apiToken', 'pinned-run')
    setApiBaseUrl('http://127.0.0.1:4000')
    expect(getApiToken()).toBe('pinned-run')
  })

  it('only our own API gets the header, never a presigned or foreign URL', () => {
    saveApiToken('s3cret')
    expect(authHeadersFor('https://api.example.com/api/sync/pull', 'https://api.example.com')).toEqual({ Authorization: 'Bearer s3cret' })
    expect(authHeadersFor('https://api.example.com/api/files/x/content', 'https://api.example.com/')).toEqual({ Authorization: 'Bearer s3cret' })
    expect(authHeadersFor('https://api.example.com.evil.net/api/sync/pull', 'https://api.example.com')).toEqual({})
    expect(authHeadersFor('https://minio.example.com/bucket/files/x?X-Amz-Signature=…', 'https://api.example.com')).toEqual({})
  })
})
