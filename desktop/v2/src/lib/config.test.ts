import { beforeEach, describe, expect, it } from 'vitest'
import { apiBaseUrl, apiBaseUrlPinned, BUILD_API_URL, parseServerUrl, saveServerUrl, setApiBaseUrl } from './config'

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
