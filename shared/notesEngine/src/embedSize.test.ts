// WAB-192 — Obsidian-style embed sizing: `![alt|640](src)` / `![alt|640x480](src)`.
// The width (and optional height) ride inside the alt text so a resize is
// ordinary markdown that survives reopening the note and syncing to mobile.
import { describe, expect, it } from 'vitest'
import { formatEmbedAlt, parseEmbedAlt, resizeEmbedInMarkdown, withEmbedSize } from './embedSize'

describe('parseEmbedAlt', () => {
  it('returns the plain label when there is no size suffix', () => {
    expect(parseEmbedAlt('cat.png')).toEqual({ label: 'cat.png', width: null, height: null })
    expect(parseEmbedAlt('')).toEqual({ label: '', width: null, height: null })
  })

  it('reads a width-only suffix', () => {
    expect(parseEmbedAlt('cat.png|640')).toEqual({ label: 'cat.png', width: 640, height: null })
  })

  it('reads a width x height suffix', () => {
    expect(parseEmbedAlt('cat.png|640x480')).toEqual({ label: 'cat.png', width: 640, height: 480 })
  })

  it('keeps earlier pipes in the label and tolerates spaces around the suffix', () => {
    expect(parseEmbedAlt('a|b | 300 ')).toEqual({ label: 'a|b', width: 300, height: null })
  })

  it('does not treat a non-numeric suffix as a size', () => {
    expect(parseEmbedAlt('cat|big')).toEqual({ label: 'cat|big', width: null, height: null })
    expect(parseEmbedAlt('cat|0')).toEqual({ label: 'cat|0', width: null, height: null })
  })

  it('handles the PDF marker label', () => {
    expect(parseEmbedAlt('📄 report.pdf|500x300')).toEqual({ label: '📄 report.pdf', width: 500, height: 300 })
  })
})

describe('formatEmbedAlt', () => {
  it('round-trips with parseEmbedAlt', () => {
    expect(formatEmbedAlt('cat.png', { width: 640 })).toBe('cat.png|640')
    expect(formatEmbedAlt('cat.png', { width: 640, height: 480 })).toBe('cat.png|640x480')
    expect(formatEmbedAlt('cat.png', {})).toBe('cat.png')
    expect(formatEmbedAlt('cat.png', { width: null, height: null })).toBe('cat.png')
    expect(parseEmbedAlt(formatEmbedAlt('a|b', { width: 12, height: 34 }))).toEqual({ label: 'a|b', width: 12, height: 34 })
  })

  it('rounds fractional pixels and drops a height without a width', () => {
    expect(formatEmbedAlt('x', { width: 199.6 })).toBe('x|200')
    expect(formatEmbedAlt('x', { height: 100 })).toBe('x')
  })
})

describe('withEmbedSize', () => {
  it('writes a size into a plain image embed', () => {
    expect(withEmbedSize('![cat](http://x/cat.png)', { width: 320 })).toBe('![cat|320](http://x/cat.png)')
  })

  it('replaces an existing size', () => {
    expect(withEmbedSize('![cat|640x480](http://x/cat.png)', { width: 200 })).toBe('![cat|200](http://x/cat.png)')
  })

  it('removes the size when none is given', () => {
    expect(withEmbedSize('![cat|640](http://x/cat.png)', {})).toBe('![cat](http://x/cat.png)')
  })

  it('preserves the PDF title marker', () => {
    expect(withEmbedSize('![📄 a.pdf](http://x/t.png "open:http://x/a.pdf")', { width: 500, height: 300 })).toBe(
      '![📄 a.pdf|500x300](http://x/t.png "open:http://x/a.pdf")',
    )
  })

  it('leaves text that is not an embed untouched', () => {
    expect(withEmbedSize('[cat](http://x/cat.png)', { width: 1 })).toBe('[cat](http://x/cat.png)')
  })
})

describe('resizeEmbedInMarkdown', () => {
  const note = 'intro\n\n![cat|100](http://x/cat.png)\n\n![📄 a.pdf](http://x/t.png "open:http://x/a.pdf")\n'

  it('rewrites the embed identified by its raw alt and src', () => {
    expect(resizeEmbedInMarkdown(note, { alt: 'cat|100', src: 'http://x/cat.png' }, { width: 320 })).toBe(
      'intro\n\n![cat|320](http://x/cat.png)\n\n![📄 a.pdf](http://x/t.png "open:http://x/a.pdf")\n',
    )
    expect(resizeEmbedInMarkdown(note, { alt: '📄 a.pdf', src: 'http://x/t.png' }, { width: 500, height: 300 })).toBe(
      'intro\n\n![cat|100](http://x/cat.png)\n\n![📄 a.pdf|500x300](http://x/t.png "open:http://x/a.pdf")\n',
    )
  })

  it('returns the note untouched when the embed is not there', () => {
    expect(resizeEmbedInMarkdown(note, { alt: 'dog', src: 'http://x/cat.png' }, { width: 1 })).toBe(note)
  })
})


it('resizes a stable file embed without dropping its PDF page destination', () => {
  expect(withEmbedSize('![[file:report#page=2|Report|500]]', { width: 320, height: 400 })).toBe('![[file:report#page=2|Report|320x400]]')
})
