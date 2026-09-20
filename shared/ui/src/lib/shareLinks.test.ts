import { beforeEach, describe, expect, it, vi } from 'vitest'
import { copyGraphLink, copyNoteLink, shareGraphUrl, shareNotePath, shareNoteUrl } from './shareLinks'
import { toasts } from './toast.svelte'

const copyText = vi.hoisted(() => vi.fn())
vi.mock('./platform', () => ({ platform: () => ({ copyText }) }))

describe('share links', () => {
  beforeEach(() => {
    copyText.mockReset().mockResolvedValue(undefined)
    toasts.items = []
  })

  it('builds the same paths the backend serves', () => {
    expect(shareNotePath('abc-123')).toBe('/share/note/abc-123')
    expect(shareNoteUrl('abc', 'https://twozero.example/')).toBe('https://twozero.example/share/note/abc')
    expect(shareGraphUrl('https://twozero.example')).toBe('https://twozero.example/share/graph')
  })

  it('copies a note link through the native clipboard', async () => {
    await copyNoteLink('abc', 'https://twozero.example')

    expect(copyText).toHaveBeenCalledWith('https://twozero.example/share/note/abc')
    expect(toasts.items[0]).toMatchObject({ kind: 'success' })
  })

  it('copies the graph link and says the names are hidden', async () => {
    await copyGraphLink('https://twozero.example')

    expect(copyText).toHaveBeenCalledWith('https://twozero.example/share/graph')
    expect(toasts.items[0].message).toMatch(/names are hidden/i)
  })

  it('reports a clipboard failure instead of throwing', async () => {
    copyText.mockRejectedValue(new Error('denied'))

    await expect(copyNoteLink('abc', 'https://twozero.example')).resolves.toBeUndefined()

    expect(toasts.items[0]).toMatchObject({ kind: 'error' })
  })
})
