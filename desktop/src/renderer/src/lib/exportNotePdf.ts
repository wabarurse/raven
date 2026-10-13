import { parseEmbedAlt, withEmbedSize, parseNote, attachmentMarkdown, buildNoteIndex, embeddedContent, type NoteDocument } from '@notes-engine'
import { createEditor, mathExtension } from 'strata-editor'
import { findMarkdownTables } from '@notes-engine/tables'
import { toast } from 'sonner'
import type { Note } from './api/types'
import { attachmentKind } from '@notes-engine/attachmentTypes'
import { acquireAttachment } from '../components/attachments/runtime'
import { loadPdf } from '../components/attachments/pdf'
import { pdfPosition } from '../components/attachments/pdfReader'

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
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')
}

// Use the editor's math parser, exporting its semantic MathML so print does not
// depend on a remote font or stylesheet.
function renderMath(latex: string, display = false): string {
  const container = document.createElement('div')
  const marker = display ? '$$' : '$'
  const view = createEditor(container, { doc: marker + latex + marker, mode: 'read', extensions: [mathExtension()] })
  const math = container.querySelector('math')
  const html = math?.outerHTML ?? '<code>' + escapeHtml(marker + latex + marker) + '</code>'
  view.destroy()
  return html
}

// Applies inline emphasis, links, and images to an already text segment. Called
// only on non-code segments so its patterns never touch code contents.
function renderEmphasis(segment: string): string {
  let s = escapeHtml(segment)
  // WAB-192: the alt may carry an Obsidian size suffix (`cat|640` / `cat|640x480`);
  // the PDF marker (`"open:<url>"` title) exports as a link to the file.
  s = s.replace(/!\[([^\]]*)\]\(([^)\s]+)(?:\s+&quot;(.*?)&quot;)?\)/g, (_m, alt: string, url: string, title?: string) => {
    const { label, width, height } = parseEmbedAlt(alt)
    if (title === 'video' || attachmentKind('', label) === 'video' || attachmentKind('', url) === 'video') return `<a href="${url}">${label} · Open original video</a>`
    if (title?.startsWith('open:') || /\.pdf(?:#|$)/i.test(label) || /\.pdf(?:#|$)/i.test(url)) { title = title?.startsWith('open:') ? title : 'open:' + url; return `<span data-pdf="${title.slice('open:'.length)}"${width ? ` data-width="${width}"` : ''}><a href="${title.slice('open:'.length)}">${label}</a></span>` }
    const size = (width ? ` width="${width}"` : '') + (height ? ` height="${height}"` : '')
    return `<img alt="${label}" src="${url}"${size} />`
  })
  s = s.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_m, label: string, url: string) => {
    return `<a href="${url}">${label}</a>`
  })
  s = s.replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
  s = s.replace(/~~([^~]+)~~/g, '<del>$1</del>')
  s = s.replace(/==([^=]+)==/g, '<mark>$1</mark>')
  s = s.replace(/\[\[([^\]|]+)(?:\|([^\]]+))?\]\]/g, (_m, target: string, alias?: string) => '<span class="note-reference">' + (alias ?? target) + '</span>')
  s = s.replace(/\[\^([\w-]+)\]/g, '<sup><a href="#fn-$1">$1</a></sup>')
  s = s.replace(/\*([^*\n]+)\*/g, '<em>$1</em>')
  s = s.replace(/(^|[^\w])_([^_\n]+)_(?=[^\w]|$)/g, '$1<em>$2</em>')
  return s
}

// Splits a line into inline-code spans and everything else, so emphasis rules only
// run on the non-code parts. Avoids placeholder tokens entirely.
function renderInline(text: string): string {
  return text
    .split(/(`[^`]+`|\$[^$\n]+\$)/g)
    .map((part) => {
      const code = part.match(/^`([^`]+)`$/)
      const math = part.match(/^\$([^$]+)\$$/)
      return code ? `<code>${escapeHtml(code[1])}</code>` : math ? renderMath(math[1]) : renderEmphasis(part)
    })
    .join('')
}

// Renders a run of lines that belong to one block (a paragraph or blockquote),
// keeping every newline as a line break. Inline formatting is applied per line so
// no emphasis pattern can span the break.
function renderLines(lines: string[]): string {
  return lines.map((line) => renderInline(line)).join('<br />')
}

export function markdownToHtml(md: string, notes: readonly NoteDocument[] = [], sourceId = '', trail: string[] = []): string {
  const cleaned = md.replace(/(`{3,}[^\n]*\n[\s\S]*?\n`{3,}|~{3,}[^\n]*\n[\s\S]*?\n~{3,}|`+[^`]*`+|%%[\s\S]*?(?:%%|$))/g, part => part.startsWith('%%') ? '' : part)
  const lines = cleaned.replace(/\r\n/g, '\n').split('\n')
  const index = buildNoteIndex(notes)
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

    const embed = /^!\[\[([^\]]+)\]\]$/.exec(line.trim())
    if (embed && notes.length) {
      flushParagraph()
      const result = embeddedContent(index, sourceId, embed[1])
      if (!result.note || trail.includes(result.note.id) || trail.length >= 4) out.push('<p>' + escapeHtml(result.note ? 'Circular note embed: ' + result.note.title : result.content) + '</p>')
      else out.push('<section class="note-embed"><strong>' + escapeHtml(result.note.title) + '</strong>' + markdownToHtml(result.content, notes, result.note.id, [...trail, result.note.id]) + '</section>')
      i++; continue
    }
    if (/^>\s*\[!([\w-]+)\]/.test(line)) {
      flushParagraph()
      const match = /^>\s*\[!([\w-]+)\][+-]?\s*(.*)$/.exec(line)!
      const quote: string[] = []
      i++
      while (i < lines.length && /^>/.test(lines[i])) quote.push(lines[i++].replace(/^>\s?/, ''))
      out.push('<aside class="callout"><strong>' + escapeHtml(match[2] || match[1]) + '</strong>' + markdownToHtml(quote.join('\n'), notes, sourceId, trail) + '</aside>')
      continue
    }
    if (line.trim() === '$$') {
      flushParagraph()
      const math: string[] = []; i++
      while (i < lines.length && lines[i].trim() !== '$$') math.push(lines[i++])
      i++; out.push(renderMath(math.join('\n'), true)); continue
    }
    const footnote = /^\[\^([\w-]+)\]:\s*(.*)$/.exec(line)
    if (footnote) { flushParagraph(); out.push('<p class="footnote" id="fn-' + escapeHtml(footnote[1]) + '"><sup>' + escapeHtml(footnote[1]) + '</sup> ' + renderInline(footnote[2]) + '</p>'); i++; continue }
    const tableText = lines.slice(i).join('\n')
    const table = findMarkdownTables(tableText).find(t => t.from === 0)
    if (table) {
      flushParagraph()
      out.push('<table>' + table.rows.map((row, r) => '<tr>' + row.map((cell, c) => { const tag = r ? 'td' : 'th'; return '<' + tag + ' style="text-align:' + (table.align[c] ?? 'left') + '">' + renderInline(cell) + '</' + tag + '>' }).join('') + '</tr>').join('') + '</table>')
      i += tableText.slice(0, table.to).split('\n').length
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

function sanitizeFileName(name: string): string {
  return (
    name
      .replace(/[/\\?%*:|"<>]/g, '')
      .replace(/\s+/g, ' ')
      .trim()
      .slice(0, 80) || 'note'
  )
}

export function buildNoteHtml(note: NoteDocument, notes: readonly NoteDocument[] = []): string {
  const title = note.title
  const body = markdownToHtml(note.content, notes, note.id, [note.id])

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
  table { border-collapse: collapse; width: 100%; margin: 12px 0; }
  td, th { border: 1px solid #ccc; padding: 8px; }
  th { background: #f2f2f5; }
  .callout, .note-embed { border-left: 3px solid #a78bfa; background: #f7f5fb; padding: 12px; margin: 12px 0; }
  .footnote { font-size: 10pt; }
  math[display=block] { margin: 16px 0; }
  .note-reference { color: #6748bb; }
</style>
</head>
<body>
<main>${body}</main>
</body>
</html>`
}

/** Make export self-contained before handing it to either native print engine. */
export async function prepareNoteHtml(note: NoteDocument, notes: readonly NoteDocument[] = []): Promise<string> {
  const normalize = async (note: NoteDocument) => {
    let content = note.content
    for (const ref of parseNote(content).references.filter(ref => ref.embed && ref.target.startsWith('file:')).reverse()) {
      const resource = await acquireAttachment({ src: ref.target, label: ref.alias ?? 'Attachment', kind: 'image' })
      try {
        const alt = parseEmbedAlt(ref.alias ?? resource.data?.name ?? 'Attachment')
        const markdown = attachmentMarkdown({ name: alt.label, mimeType: resource.data?.mime ?? 'image/png', url: ref.target })
        content = content.slice(0, ref.from) + withEmbedSize(markdown, alt) + content.slice(ref.to)
      }
      finally { resource.release() }
    }
    return { ...note, content }
  }
  const normalized = await normalize(note)
  const index = buildNoteIndex(notes), converted = new Map([[note.id, normalized]])
  const visit = async (source: NoteDocument, depth: number) => {
    if (depth >= 4) return
    for (const ref of parseNote(source.content).references.filter(ref => ref.embed && !ref.target.startsWith('file:'))) {
      const target = embeddedContent(index, source.id, ref.target).note
      if (target && !converted.has(target.id)) { converted.set(target.id, await normalize(target)); await visit(target, depth + 1) }
    }
  }
  await visit(note, 0)
  const embeddedNotes = notes.map(other => converted.get(other.id) ?? other)
  const doc = new DOMParser().parseFromString(buildNoteHtml(normalized, embeddedNotes), 'text/html')
  for (const image of doc.querySelectorAll<HTMLImageElement>('img')) {
    const resource = await acquireAttachment({ src: image.getAttribute('src')!, label: image.alt, kind: 'image' })
    try {
      const blob = resource.data ? new Blob([new Uint8Array(resource.data.bytes)], { type: resource.data.mime }) : await (await fetch(resource.src)).blob()
      image.src = await new Promise<string>((resolve, reject) => { const reader = new FileReader(); reader.onload = () => resolve(String(reader.result)); reader.onerror = () => reject(new Error('Could not export image: ' + image.alt)); reader.readAsDataURL(blob) })
    } finally { resource.release() }
  }
  for (const embed of doc.querySelectorAll<HTMLElement>('[data-pdf]')) {
    const src = embed.dataset.pdf!, resource = await acquireAttachment({ src, label: embed.textContent ?? 'PDF', kind: 'pdf' })
    const task = loadPdf(resource.data?.bytes ?? resource.src)
    try {
      const pdf = await task.promise, number = Math.max(1, Math.min(pdf.numPages, pdfPosition(src).page))
      const page = await pdf.getPage(number), base = page.getViewport({ scale: 1 })
      const viewport = page.getViewport({ scale: Math.min(2, 1400 / base.width) })
      const canvas = document.createElement('canvas'); canvas.width = Math.ceil(viewport.width); canvas.height = Math.ceil(viewport.height)
      await page.render({ canvas, viewport }).promise
      const image = doc.createElement('img'); image.src = canvas.toDataURL('image/png'); image.alt = `${embed.textContent}, page ${number}`
      image.style.display = 'block'; if (embed.dataset.width) image.width = Number(embed.dataset.width)
      embed.prepend(image); canvas.width = canvas.height = 0
      const link = embed.querySelector('a'); if (link) { link.href = src.split('#')[0] + '#page=' + number; link.textContent += ` · Page ${number} of ${pdf.numPages} · Open original PDF` }
    } finally { await task.destroy(); resource.release() }
  }
  return '<!doctype html>' + doc.documentElement.outerHTML
}

// Builds a print-ready HTML document from a note and hands it to the main process,
// which renders the PDF and prompts the user for a save location.
export async function exportNotePdf(note: Note, notes: readonly NoteDocument[] = []): Promise<void> {
  if (!window.pdf?.exportNote) {
    toast.error('PDF export is unavailable')
    return
  }

  const fileName = `${sanitizeFileName(note.title)}.pdf`

  try {
    const html = await prepareNoteHtml(note, notes)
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
