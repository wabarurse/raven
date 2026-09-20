import { describe, expect, it, vi, beforeEach } from 'vitest'
import { shareGraphUrl, shareNotePath, shareNoteUrl } from './shareLinks'
import { openGraphLink, openNoteLink } from './openShareLink'

const toast = vi.hoisted(() => ({ success: vi.fn(), error: vi.fn() }))
vi.mock('sonner', () => ({ toast }))

describe('share links', () => {
  beforeEach(() => { toast.success.mockClear(); toast.error.mockClear() })

  it('builds the note share path the backend serves', () => {
    expect(shareNotePath('abc-123')).toBe('/share/note/abc-123')
  })

  it('joins the path onto the API origin without doubling the slash', () => {
    expect(shareNoteUrl('abc', 'https://twozero.example')).toBe('https://twozero.example/share/note/abc')
    expect(shareNoteUrl('abc', 'https://twozero.example/')).toBe('https://twozero.example/share/note/abc')
    expect(shareGraphUrl('https://twozero.example')).toBe('https://twozero.example/share/graph')
  })

  it('opens a public note in the system browser', () => {
    const open = vi.fn()
    vi.stubGlobal('open', open)

    openNoteLink({ id: 'abc', isPublic: true }, 'https://twozero.example')

    expect(open).toHaveBeenCalledWith('https://twozero.example/share/note/abc', '_blank', 'noopener')
    expect(toast.error).not.toHaveBeenCalled()
  })

  it('refuses to open a private note, because the server would 404', () => {
    const open = vi.fn()
    vi.stubGlobal('open', open)

    openNoteLink({ id: 'abc', isPublic: false }, 'https://twozero.example')

    expect(open).not.toHaveBeenCalled()
    expect(toast.error.mock.calls[0][0]).toMatch(/private/i)
  })

  it('opens the graph, which needs no note to be public', () => {
    const open = vi.fn()
    vi.stubGlobal('open', open)

    openGraphLink('https://twozero.example')

    expect(open).toHaveBeenCalledWith('https://twozero.example/share/graph', '_blank', 'noopener')
  })
})
