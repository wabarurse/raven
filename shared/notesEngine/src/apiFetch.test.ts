import { afterEach, describe, expect, it, vi } from 'vitest'
import { apiFetch, ApiTokenRejectedError, authHeaders, authHeadersFor, isApiTokenRejected, setApiToken } from './apiFetch'

const BASE = 'https://api.example.com'

function fakeFetch(status: number, body: unknown) {
  const spy = vi.fn(async () => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } }))
  vi.stubGlobal('fetch', spy)
  return spy
}

describe('apiFetch api token', () => {
  afterEach(() => { setApiToken(null); vi.unstubAllGlobals() })

  it('sends nothing without a token (open server keeps working)', async () => {
    const spy = fakeFetch(200, { data: { ok: true } })
    await expect(apiFetch(BASE, '/api/sync/pull')).resolves.toEqual({ ok: true })
    const headers = (spy.mock.calls[0] as unknown as [string, RequestInit])[1].headers as Record<string, string>
    expect(headers.Authorization).toBeUndefined()
    expect(authHeaders()).toEqual({})
  })

  it('sends the stored token as a bearer header on every call', async () => {
    setApiToken('  s3cret ')
    const spy = fakeFetch(200, { data: [] })
    await apiFetch(BASE, '/api/hnotes', { method: 'POST', body: '{}' })
    const [url, init] = spy.mock.calls[0] as unknown as [string, RequestInit]
    expect(url).toBe(BASE + '/api/hnotes')
    expect((init.headers as Record<string, string>).Authorization).toBe('Bearer s3cret')
    expect((init.headers as Record<string, string>)['Content-Type']).toBe('application/json')
  })

  it('a 401 is the typed "api token rejected" error, not a generic failure', async () => {
    setApiToken('wrong')
    fakeFetch(401, { error: { code: 'UNAUTHORIZED', message: 'missing or invalid api token' } })
    const err = await apiFetch(BASE, '/api/sync/pull').catch((e: unknown) => e)
    expect(err).toBeInstanceOf(ApiTokenRejectedError)
    expect((err as Error).message).toContain('api token rejected')
    expect(isApiTokenRejected(err)).toBe(true)
  })

  it('isApiTokenRejected recognises every 401 shape and nothing else', () => {
    expect(isApiTokenRejected({ code: 'UNAUTHORIZED', message: 'x' })).toBe(true)
    expect(isApiTokenRejected({ status: 401 })).toBe(true)
    expect(isApiTokenRejected(new Error('blob download failed (401): https://api.example.com/api/files/x/content'))).toBe(true)
    expect(isApiTokenRejected(new Error('blob download failed (500): …'))).toBe(false)
    expect(isApiTokenRejected({ code: 'NOT_FOUND', status: 404 })).toBe(false)
    expect(isApiTokenRejected(new TypeError('Load failed'))).toBe(false)
    expect(isApiTokenRejected(null)).toBe(false)
  })

  it('authHeadersFor limits the token to our own API origin', () => {
    setApiToken('t')
    expect(authHeadersFor(BASE + '/api/files/1/content', BASE)).toEqual({ Authorization: 'Bearer t' })
    expect(authHeadersFor(BASE + '/api/files/1/content', BASE + '/')).toEqual({ Authorization: 'Bearer t' })
    expect(authHeadersFor('https://api.example.com.evil/api/x', BASE)).toEqual({})
    expect(authHeadersFor('https://minio.local/bucket/k?X-Amz-Signature=1', BASE)).toEqual({})
    expect(authHeadersFor(BASE + '/api/x', '')).toEqual({})
  })
})
