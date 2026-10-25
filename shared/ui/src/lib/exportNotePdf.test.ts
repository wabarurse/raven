// WAB-194 — "export pdf doesnt show new lines": a note typed as two lines
// (`hello1⏎hello2`) exported as the single line "hello1 hello2". The editor shows
// every newline as its own line, so the PDF must too: consecutive lines inside a
// paragraph become <br /> line breaks instead of being glued with a space.
import { describe, expect, it } from 'vitest'
import { buildNoteHtml, markdownToHtml } from './exportNotePdf'
import type { Note } from '@notes-engine/types'

const note = (content: string): Note =>
  ({
    id: 'n1',
    title: 'Saved title',
    content,
    created_at: '2026-09-08T00:00:00Z',
    updated_at: '2026-09-08T00:00:00Z',
  }) as unknown as Note

describe('markdownToHtml — WAB-194 newlines', () => {
  it('keeps a single newline inside a paragraph as a line break', () => {
    const html = markdownToHtml('hello1\nhello2')
    expect(html).toBe('<p>hello1<br />hello2</p>')
    expect(html).not.toContain('hello1 hello2')
  })

  it('renders every line of a multi-line paragraph on its own line', () => {
    expect(markdownToHtml('one\ntwo\nthree')).toBe('<p>one<br />two<br />three</p>')
  })

  it('still splits paragraphs on a blank line', () => {
    expect(markdownToHtml('hello1\n\nhello2')).toBe('<p>hello1</p>\n<p>hello2</p>')
  })

  it('treats CRLF newlines the same way', () => {
    expect(markdownToHtml('hello1\r\nhello2')).toBe('<p>hello1<br />hello2</p>')
  })

  it('keeps line breaks inside a blockquote', () => {
    expect(markdownToHtml('> hello1\n> hello2')).toBe('<blockquote>hello1<br />hello2</blockquote>')
  })

  it('does not put a break before a heading or list that follows a paragraph', () => {
    expect(markdownToHtml('intro\n# Title\n- item')).toBe('<p>intro</p>\n<h1>Title</h1>\n<ul><li>item</li></ul>')
  })

  it('still applies inline formatting on each line', () => {
    expect(markdownToHtml('**bold**\n`code`')).toBe('<p><strong>bold</strong><br /><code>code</code></p>')
  })
})

describe('buildNoteHtml — WAB-194', () => {
  it('exports the ticket example with a line break between the two lines', () => {
    const html = buildNoteHtml(note('hello1\nhello2'))
    expect(html).toContain('<title>Saved title</title>')
    expect(html).toContain('<p>hello1<br />hello2</p>')
    expect(html).not.toContain('hello1 hello2')
  })
})

describe('core note export formatting', () => {
  it('exports math, callouts, tables, comments, footnotes and heading embeds', () => {
    const target = { id: 'target', title: 'Target', content: '# Destination\n\nEmbedded body.\n\n# Next\nExcluded section.' }
    const html = markdownToHtml('Inline $E=mc^2$.\n\n> [!info] Details\n> ==Highlighted==\n\n| A | B |\n| --- | --- |\n| One | Two |\n\n![[Target#Destination]]\n\nA footnote[^1].\n[^1]: Footnote detail.\n\nBefore %%secret%% after\n\n`%%literal%%`', [target], 'source')
    expect(html).toContain('<math')
    expect(html).toContain('<aside class="callout">')
    expect(html).toContain('<mark>Highlighted</mark>')
    expect(html).toContain('<table>')
    expect(html).toContain('Embedded body.')
    expect(html).not.toContain('Excluded section.')
    expect(html).toContain('id="fn-1"')
    expect(html).toContain('Before  after')
    expect(html).not.toContain('secret')
    expect(html).toContain('<code>%%literal%%</code>')
  })
  it('keeps an existing PDF attachment as an export link', () => {
    expect(markdownToHtml('![report.pdf](https://example.test/thumbnail "open:https://example.test/report.pdf")')).toContain('<a href="https://example.test/report.pdf">report.pdf</a>')
  })
})

it('exports videos as links to originals instead of broken images', () => {
  for (const md of ['![Holiday|320](https://site/api/files/clip/content "video")', '![clip.mp4](https://site/api/files/clip/content)']) {
    const html = markdownToHtml(md)
    expect(html).toContain('href="https://site/api/files/clip/content"')
    expect(html).toContain('Open original video')
    expect(html).not.toContain('<img')
  }
})
