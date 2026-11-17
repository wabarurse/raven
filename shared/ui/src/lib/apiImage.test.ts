import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ApiTokenRejectedError, setApiToken } from '@notes-engine/apiFetch'
import { fetchApiImage, isApiUrl } from './apiImage'

const BASE = 'https://api.example.com'

describe('api images (previews an <img> cannot authenticate)', () => {
  const fetchMock = vi.fn()
  beforeEach(() => {
    vi.stubGlobal('fetch', fetchMock)
    vi.stubGlobal('URL', Object.assign(URL, { createObjectURL: vi.fn(() => 'blob:preview-1') }))
    setApiToken('secret')
  })
  afterEach(() => { vi.unstubAllGlobals(); fetchMock.mockReset(); setApiToken(null) })

  it('recognises only URLs on our API origin', () => {
    expect(isApiUrl(`${BASE}/api/hnotes/h1/pages/p1/blobs/preview?v=1`, BASE)).toBe(true)
    expect(isApiUrl(`${BASE}/api/hnotes/h1/preview`, BASE + '/')).toBe(true)
    expect(isApiUrl('https://api.example.com.evil.net/api/x', BASE)).toBe(false)
    expect(isApiUrl('https://minio.example.com/bucket/key?X-Amz-Signature=…', BASE)).toBe(false)
    expect(isApiUrl('blob:tauri://localhost/abc', BASE)).toBe(false)
    expect(isApiUrl('data:image/png;base64,AAA', BASE)).toBe(false)
    expect(isApiUrl(`${BASE}/api/x`, '')).toBe(false)
  })

  it('fetches with the stored token, keeps the ?v= buster, and hands back an object URL', async () => {
    fetchMock.mockResolvedValue(new Response(new Blob([new Uint8Array([1, 2, 3])], { type: 'image/png' }), { status: 200 }))
    const url = `${BASE}/api/hnotes/h1/pages/p1/blobs/preview?v=2026`
    await expect(fetchApiImage(url, undefined, BASE)).resolves.toBe('blob:preview-1')
    expect(fetchMock).toHaveBeenCalledTimes(1)
    const [called, init] = fetchMock.mock.calls[0] as [string, RequestInit]
    expect(called).toBe(url)
    expect(init.headers).toEqual({ Authorization: 'Bearer secret' })
    expect(URL.createObjectURL).toHaveBeenCalledTimes(1)
  })

  it('sends nothing without a token (open server) and nothing to a foreign origin', async () => {
    setApiToken(null)
    fetchMock.mockImplementation(async () => new Response(new Blob(['x']), { status: 200 }))
    await fetchApiImage(`${BASE}/api/hnotes/h1/preview`, undefined, BASE)
    expect((fetchMock.mock.calls[0][1] as RequestInit).headers).toEqual({})
    setApiToken('secret')
    await fetchApiImage('https://minio.example.com/bucket/key', undefined, BASE)
    expect((fetchMock.mock.calls[1][1] as RequestInit).headers).toEqual({})
  })

  it('a 401 is the typed "api token rejected" error; other failures are plain errors', async () => {
    fetchMock.mockResolvedValueOnce(new Response('', { status: 401 }))
    await expect(fetchApiImage(`${BASE}/api/hnotes/h1/preview`, undefined, BASE)).rejects.toBeInstanceOf(ApiTokenRejectedError)
    fetchMock.mockResolvedValueOnce(new Response('', { status: 404 }))
    await expect(fetchApiImage(`${BASE}/api/hnotes/h1/preview`, undefined, BASE)).rejects.toThrow(/image failed \(404\)/)
    expect(URL.createObjectURL).not.toHaveBeenCalled()
  })
})
