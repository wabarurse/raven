import { beforeEach, describe, expect, it, vi } from 'vitest'
import { copySubgraphLink, openGraphLink, openNoteLink, shareGraphUrl, shareNotePath, shareNoteUrl, shareSubgraphPath, shareSubgraphUrl } from './shareLinks'
import { toasts } from './toast.svelte'

const openExternal = vi.hoisted(() => vi.fn())
const copyText = vi.hoisted(() => vi.fn())
vi.mock('./platform', () => ({ platform: () => ({ openExternal, copyText }) }))

describe('share links', () => {
  beforeEach(() => {
    openExternal.mockReset().mockResolvedValue(undefined)
    copyText.mockReset().mockResolvedValue(undefined)
    toasts.items = []
  })

  it('builds the same paths the backend serves', () => {
    expect(shareNotePath('abc-123')).toBe('/share/note/abc-123')
    expect(shareSubgraphPath('abc-123')).toBe('/share/graph/abc-123')
    expect(shareNoteUrl('abc', 'https://twozero.example')).toBe('https://twozero.example/share/note/abc')
    expect(shareNoteUrl('abc', 'https://twozero.example/')).toBe('https://twozero.example/share/note/abc')
    expect(shareGraphUrl('https://twozero.example')).toBe('https://twozero.example/share/graph')
    expect(shareSubgraphUrl('abc', 'https://twozero.example')).toBe('https://twozero.example/share/graph/abc')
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

  it('copies a public note\'s subgraph link through the platform clipboard', async () => {
    await copySubgraphLink({ id: 'abc', isPublic: true }, 'https://twozero.example')

    expect(copyText).toHaveBeenCalledWith('https://twozero.example/share/graph/abc')
    expect(toasts.items[0]).toMatchObject({ kind: 'success', message: 'Link copied' })
  })

  it('refuses to copy a private note\'s subgraph link, because the server would 404', async () => {
    await copySubgraphLink({ id: 'abc', isPublic: false }, 'https://twozero.example')

    expect(copyText).not.toHaveBeenCalled()
    expect(toasts.items[0]).toMatchObject({ kind: 'error' })
    expect(toasts.items[0].message).toMatch(/private/i)
  })

  it('reports a clipboard failure instead of throwing', async () => {
    copyText.mockRejectedValue(new Error('no clipboard'))

    await expect(copySubgraphLink({ id: 'abc', isPublic: true }, 'https://twozero.example')).resolves.toBeUndefined()

    expect(toasts.items[0]).toMatchObject({ kind: 'error' })
  })
})
