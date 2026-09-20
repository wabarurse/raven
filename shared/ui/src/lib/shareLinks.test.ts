import { beforeEach, describe, expect, it, vi } from 'vitest'
import { openGraphLink, openNoteLink, shareGraphUrl, shareNotePath, shareNoteUrl } from './shareLinks'
import { toasts } from './toast.svelte'

const openExternal = vi.hoisted(() => vi.fn())
vi.mock('./platform', () => ({ platform: () => ({ openExternal }) }))

describe('share links', () => {
  beforeEach(() => {
    openExternal.mockReset().mockResolvedValue(undefined)
    toasts.items = []
  })

  it('builds the same paths the backend serves', () => {
    expect(shareNotePath('abc-123')).toBe('/share/note/abc-123')
    expect(shareNoteUrl('abc', 'https://twozero.example/')).toBe('https://twozero.example/share/note/abc')
    expect(shareGraphUrl('https://twozero.example')).toBe('https://twozero.example/share/graph')
  })

  it('opens a public note through the platform bridge', async () => {
    await openNoteLink({ id: 'abc', isPublic: true }, 'https://twozero.example')

    expect(openExternal).toHaveBeenCalledWith('https://twozero.example/share/note/abc')
    expect(toasts.items).toEqual([])
  })

  it('refuses to open a private note, because the server would 404', async () => {
    await openNoteLink({ id: 'abc', isPublic: false }, 'https://twozero.example')

    expect(openExternal).not.toHaveBeenCalled()
    expect(toasts.items[0]).toMatchObject({ kind: 'error' })
    expect(toasts.items[0].message).toMatch(/private/i)
  })

  it('opens the graph, which needs no note to be public', async () => {
    await openGraphLink('https://twozero.example')

    expect(openExternal).toHaveBeenCalledWith('https://twozero.example/share/graph')
  })

  it('reports a failure to reach the browser instead of throwing', async () => {
    openExternal.mockRejectedValue(new Error('no opener'))

    await expect(openGraphLink('https://twozero.example')).resolves.toBeUndefined()

    expect(toasts.items[0]).toMatchObject({ kind: 'error' })
  })
})
