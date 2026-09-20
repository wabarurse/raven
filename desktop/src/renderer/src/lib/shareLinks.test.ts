import { describe, expect, it, vi, beforeEach, afterEach } from 'vitest'
import { shareGraphUrl, shareNotePath, shareNoteUrl } from './shareLinks'
import { copyGraphLink, copyNoteLink } from './copyShareLink'

const toast = vi.hoisted(() => ({ success: vi.fn(), error: vi.fn() }))
vi.mock('sonner', () => ({ toast }))

describe('share links', () => {
  beforeEach(() => { toast.success.mockClear(); toast.error.mockClear() })
  afterEach(() => { vi.unstubAllGlobals() })

  it('builds the note share path the backend serves', () => {
    expect(shareNotePath('abc-123')).toBe('/share/note/abc-123')
  })

  it('joins the path onto the API origin without doubling the slash', () => {
    expect(shareNoteUrl('abc', 'https://twozero.example')).toBe('https://twozero.example/share/note/abc')
    expect(shareNoteUrl('abc', 'https://twozero.example/')).toBe('https://twozero.example/share/note/abc')
  })

  it('copies the link and confirms it', async () => {
    const writeText = vi.fn().mockResolvedValue(undefined)
    vi.stubGlobal('navigator', { clipboard: { writeText } })

    await copyNoteLink('abc', 'https://twozero.example')

    expect(writeText).toHaveBeenCalledWith('https://twozero.example/share/note/abc')
    expect(toast.success).toHaveBeenCalled()
    expect(toast.error).not.toHaveBeenCalled()
  })

  it('builds the graph link the backend serves', () => {
    expect(shareGraphUrl('https://twozero.example')).toBe('https://twozero.example/share/graph')
    expect(shareGraphUrl('https://twozero.example/')).toBe('https://twozero.example/share/graph')
  })

  it('copies the graph link and says the names are hidden', async () => {
    const writeText = vi.fn().mockResolvedValue(undefined)
    vi.stubGlobal('navigator', { clipboard: { writeText } })

    await copyGraphLink('https://twozero.example')

    expect(writeText).toHaveBeenCalledWith('https://twozero.example/share/graph')
    expect(toast.success.mock.calls[0][0]).toMatch(/names are hidden/i)
  })

  it('reports a clipboard failure instead of throwing', async () => {
    vi.stubGlobal('navigator', { clipboard: { writeText: vi.fn().mockRejectedValue(new Error('denied')) } })

    await expect(copyNoteLink('abc', 'https://twozero.example')).resolves.toBeUndefined()

    expect(toast.error).toHaveBeenCalled()
    expect(toast.success).not.toHaveBeenCalled()
  })
})
