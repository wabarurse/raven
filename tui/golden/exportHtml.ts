// shared/ui/src/lib/exportNotePdf.ts — the HTML a note exports as: `markdownToHtml`,
// `buildNoteHtml`, `sanitizeFileName`. Hand-written cases (seeded from exportNotePdf.test.ts)
// and generated ones, assembled by a seeded generator from the tokens the patterns care about;
// the generated inputs are written next to their results so the Rust side never reproduces the
// generator. An input the original throws on is recorded as `throws` (the port does not throw).
//
// Math: the original typesets `$…$` with strata-editor (KaTeX in a DOM), which the terminal
// app does not have. run.mjs stands an inert editor in for this module, so `renderMath` takes
// its own no-`<math>` branch — the LaTeX source in a `<code>` — which is what the port emits.
import './runes'
import { buildNoteHtml, markdownToHtml, sanitizeFileName } from '../../shared/ui/src/lib/exportNotePdf'

type Doc = { id: string; title: string; content: string }
type Markdown = { name?: string; md: string; notes?: Doc[]; sourceId?: string }
type Fuzz = { seed: number; count: number; tokens: string[]; notes: Doc[] }
type Cases = { markdown: Markdown[]; documents: { note: Doc; notes?: Doc[] }[]; fileNames: string[]; fuzz: Fuzz }

/** mulberry32: small, seeded, the same sequence on every machine. */
function random(seed: number): () => number {
  let state = seed >>> 0
  return () => {
    state = (state + 0x6d2b79f5) >>> 0
    let t = state
    t = Math.imul(t ^ (t >>> 15), t | 1)
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61)
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
}

function rendered({ md, notes = [], sourceId = '' }: Markdown): unknown {
  try {
    return { md, notes, sourceId, html: markdownToHtml(md, notes, sourceId) }
  } catch (error) {
    return { md, notes, sourceId, throws: error instanceof Error ? error.name : String(error) }
  }
}

export function exportHtml(cases: Cases): unknown {
  // The only DOM `renderMath` touches: a container the inert editor leaves empty.
  ;(globalThis as { document?: unknown }).document = { createElement: () => ({ querySelector: () => null }) }
  const next = random(cases.fuzz.seed)
  const pick = <T>(items: T[]): T => items[Math.floor(next() * items.length)]
  const generated = Array.from({ length: cases.fuzz.count }, (_, n): Markdown => {
    const md = Array.from({ length: 1 + Math.floor(next() * 14) }, () => pick(cases.fuzz.tokens)).join('')
    return n % 3 === 0 ? { md, notes: cases.fuzz.notes, sourceId: 'source' } : { md }
  })
  return {
    markdown: [...cases.markdown, ...generated].map(rendered),
    documents: cases.documents.map(({ note, notes = [] }) => ({ note, notes, html: buildNoteHtml(note, notes) })),
    fileNames: cases.fileNames.map(name => ({ name, fileName: sanitizeFileName(name) })),
  }
}
