import { parseEmbedAlt } from '@notes-engine'
import { toast } from 'sonner'
import type { Note } from './api/types'

// window.pdf is exposed by the preload bridge (src/preload/index.ts). Declared
// locally here, mirroring how lib/sync.ts types window.sync, because the renderer
// tsconfig does not include the preload type declarations.
type PdfBridge = {
  exportNote: (
    html: string,
    defaultFileName: string
  ) => Promise<{ ok: boolean; canceled?: boolean; path?: string; error?: string }>
}

declare global {
  interface Window {
    pdf: PdfBridge
  }
}

function escapeHtml(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
}

// Minimal, dependency-free markdown to HTML for note export. Covers the block and
// inline constructs the notes editor produces; anything unrecognized falls through
// as an escaped paragraph, so output is always safe HTML.

// Applies inline emphasis, links, and images to an already text segment. Called
// only on non-code segments so its patterns never touch code contents.
function renderEmphasis(segment: string): string {
  let s = escapeHtml(segment)
  // WAB-192: the alt may carry an Obsidian size suffix (`cat|640` / `cat|640x480`);
  // the PDF marker (`"open:<url>"` title) exports as a link to the file.
  s = s.replace(/!\[([^\]]*)\]\(([^)\s]+)(?:\s+"([^"]*)")?\)/g, (_m, alt: string, url: string, title?: string) => {
    const { label, width, height } = parseEmbedAlt(alt)
    if (title?.startsWith('open:')) return `<a href="${title.slice('open:'.length)}">${label}</a>`
    const size = (width ? ` width="${width}"` : '') + (height ? ` height="${height}"` : '')
    return `<img alt="${label}" src="${url}"${size} />`
  })
  s = s.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_m, label: string, url: string) => {
    return `<a href="${url}">${label}</a>`
  })
  s = s.replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
  s = s.replace(/\*([^*\n]+)\*/g, '<em>$1</em>')
  s = s.replace(/(^|[^\w])_([^_\n]+)_(?=[^\w]|$)/g, '$1<em>$2</em>')
  return s
}

// Splits a line into inline-code spans and everything else, so emphasis rules only
// run on the non-code parts. Avoids placeholder tokens entirely.
function renderInline(text: string): string {
  return text
    .split(/(`[^`]+`)/g)
    .map((part) => {
      const code = part.match(/^`([^`]+)`$/)
      return code ? `<code>${escapeHtml(code[1])}</code>` : renderEmphasis(part)
    })
    .join('')
}

// Renders a run of lines that belong to one block (a paragraph or blockquote),
// keeping every newline as a line break. Inline formatting is applied per line so
// no emphasis pattern can span the break.
function renderLines(lines: string[]): string {
  return lines.map((line) => renderInline(line)).join('<br />')
}

export function markdownToHtml(md: string): string {
  const lines = md.replace(/\r\n/g, '\n').split('\n')
  const out: string[] = []
  let paragraph: string[] = []
  let i = 0

  // WAB-194: consecutive lines stay on separate lines. The editor shows every
  // newline as its own line, so a paragraph typed as `hello1⏎hello2` must not
  // collapse to "hello1 hello2" in the PDF — each line becomes a <br /> break.
  const flushParagraph = (): void => {
    if (paragraph.length) {
      out.push(`<p>${renderLines(paragraph)}</p>`)
      paragraph = []
    }
  }

  while (i < lines.length) {
    const line = lines[i]

    if (/^```/.test(line)) {
      flushParagraph()
      const code: string[] = []
      i++
      while (i < lines.length && !/^```/.test(lines[i])) {
        code.push(lines[i])
        i++
      }
      i++ // consume closing fence
      out.push(`<pre><code>${escapeHtml(code.join('\n'))}</code></pre>`)
      continue
    }

    if (line.trim() === '') {
      flushParagraph()
      i++
      continue
    }

    const heading = line.match(/^(#{1,6})\s+(.*)$/)
    if (heading) {
      flushParagraph()
      const level = heading[1].length
      out.push(`<h${level}>${renderInline(heading[2].trim())}</h${level}>`)
      i++
      continue
    }

    if (/^\s*([-*_])(\s*\1){2,}\s*$/.test(line)) {
      flushParagraph()
      out.push('<hr />')
      i++
      continue
    }

    if (/^>\s?/.test(line)) {
      flushParagraph()
      const quote: string[] = []
      while (i < lines.length && /^>\s?/.test(lines[i])) {
        quote.push(lines[i].replace(/^>\s?/, ''))
        i++
      }
      out.push(`<blockquote>${renderLines(quote)}</blockquote>`)
      continue
    }

    if (/^\s*[-*+]\s+/.test(line)) {
      flushParagraph()
      const items: string[] = []
      while (i < lines.length && /^\s*[-*+]\s+/.test(lines[i])) {
        const body = lines[i].replace(/^\s*[-*+]\s+/, '')
        const task = body.match(/^\[([ xX])\]\s+(.*)$/)
        if (task) {
          const checked = task[1].toLowerCase() === 'x' ? ' checked' : ''
          items.push(
            `<li class="task"><input type="checkbox" disabled${checked} /> ${renderInline(task[2])}</li>`
          )
        } else {
          items.push(`<li>${renderInline(body)}</li>`)
        }
        i++
      }
      out.push(`<ul>${items.join('')}</ul>`)
      continue
    }

    if (/^\s*\d+\.\s+/.test(line)) {
      flushParagraph()
      const items: string[] = []
      while (i < lines.length && /^\s*\d+\.\s+/.test(lines[i])) {
        items.push(`<li>${renderInline(lines[i].replace(/^\s*\d+\.\s+/, ''))}</li>`)
        i++
      }
      out.push(`<ol>${items.join('')}</ol>`)
      continue
    }

    paragraph.push(line.trim())
    i++
  }

  flushParagraph()
  return out.join('\n')
}

// First non-empty line, stripped of a leading heading marker: used as the document
// title and to derive the default filename.
function noteTitle(content: string): string {
  const first = content.split('\n').find((l) => l.trim()) ?? ''
  return first.replace(/^#+\s*/, '').trim().slice(0, 80) || 'Untitled note'
}

function sanitizeFileName(name: string): string {
  return (
    name
      .replace(/[/\\?%*:|"<>]/g, '')
      .replace(/\s+/g, ' ')
      .trim()
      .slice(0, 80) || 'note'
  )
}

export function buildNoteHtml(note: Note): string {
  const title = noteTitle(note.content)
  const body = markdownToHtml(note.content)

  return `<!doctype html>
<html>
<head>
<meta charset="utf-8" />
<title>${escapeHtml(title)}</title>
<style>
  @page { margin: 24mm 18mm; }
  * { box-sizing: border-box; }
  body {
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Helvetica, Arial, sans-serif;
    color: #1a1a1a;
    line-height: 1.6;
    font-size: 12pt;
    margin: 0;
  }
  h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.4em 0 0.5em; }
  h1 { font-size: 20pt; } h2 { font-size: 16pt; } h3 { font-size: 14pt; }
  p { margin: 0.6em 0; }
  a { color: #2563eb; text-decoration: none; }
  code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 90%;
    background: #f3f3f3; padding: 1px 4px; border-radius: 3px; }
  pre { background: #f6f8fa; border: 1px solid #e5e7eb; border-radius: 6px;
    padding: 12px; overflow-x: auto; }
  pre code { background: none; padding: 0; }
  blockquote { margin: 0.8em 0; padding: 2px 14px; border-left: 3px solid #d1d5db; color: #555; }
  ul, ol { margin: 0.6em 0; padding-left: 1.5em; }
  li { margin: 0.2em 0; }
  li.task { list-style: none; margin-left: -1.2em; }
  li.task input { margin-right: 6px; }
  hr { border: none; border-top: 1px solid #ddd; margin: 1.5em 0; }
  img { max-width: 100%; }
</style>
</head>
<body>
<main>${body}</main>
</body>
</html>`
}

// Builds a print-ready HTML document from a note and hands it to the main process,
// which renders the PDF and prompts the user for a save location.
export async function exportNotePdf(note: Note): Promise<void> {
  if (!window.pdf?.exportNote) {
    toast.error('PDF export is unavailable')
    return
  }

  const html = buildNoteHtml(note)
  const fileName = `${sanitizeFileName(noteTitle(note.content))}.pdf`

  try {
    const result = await window.pdf.exportNote(html, fileName)
    if (result.ok) {
      toast.success('Note exported as PDF')
    } else if (!result.canceled) {
      toast.error(result.error ?? 'Failed to export PDF')
    }
  } catch (err) {
    toast.error(err instanceof Error ? err.message : 'Failed to export PDF')
  }
}
