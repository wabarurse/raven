// WAB-248 "Refine": a local LLM rewrites a note's rough text as clean,
// structured markdown — same content, spelling and grammar fixed. Everything
// here is framework- and platform-free: the model itself comes in through the
// `RefineModel` adapter (desktop runs Gemma on WebGPU, see v1's
// lib/refine/webLlmModel.ts), and `RefineSession` is the state machine both
// UIs (React v1, Svelte v2) render.

export type ChatMessage = { role: 'user' | 'assistant'; content: string }
export type RefineLoadProgress = { progress: number; text: string }

/** The one door to the model. Implementations keep it loaded between runs. */
export interface RefineModel {
  /** Download (first run only) and start the model; resolves once it can generate. */
  load(onProgress: (progress: RefineLoadProgress) => void): Promise<void>
  /** Stream one completion. Resolves with the whole reply; rejects with an AbortError when `signal` fires. */
  complete(messages: ChatMessage[], onDelta: (delta: string) => void, signal: AbortSignal): Promise<string>
}

/** Characters of note text per request. Gemma's window is 4k tokens and the reply is about as long as the input. */
export const REFINE_CHUNK_CHARS = 3000

// Gemma has no system role, so the instructions lead the user turn.
function instructions(title: string, part: number, parts: number): string {
  return `You are a careful copy editor. Rewrite the rough notes below as clean, well-structured Markdown.
Rules:
- Keep ALL of the information: every fact, name, number, date, link, idea and to-do. Never summarize, shorten, drop or invent anything.
- Fix spelling, grammar and punctuation. Otherwise keep the author's own wording and voice.
- Structure it: "## " headings to group related points, bullet lists, numbered lists for steps, "- [ ] " for to-dos, **bold** for key terms, a table only when the notes compare several things.
- The note is already titled "${title || 'Untitled'}": do not add a "# " title.
- Keep existing Markdown, [[wiki links]], ![[embeds]], URLs, \`code\` and #tags exactly as written.
- Write in the same language as the notes.
- Reply with the Markdown only: no preamble, no explanation, no code fence around it.${parts > 1 ? `\nThis is part ${part} of ${parts} of one note; format just this part.` : ''}

Notes:
`
}

export function refineMessages(text: string, title = '', part = 1, parts = 1): ChatMessage[] {
  return [{ role: 'user', content: instructions(title, part, parts) + text }]
}

export type RefineSegment = { kind: 'text' | 'verbatim'; text: string }

/**
 * Split a note into the pieces the model sees. Front matter and fenced code
 * blocks pass through untouched (`verbatim`); the prose between them is packed
 * paragraph by paragraph into chunks of at most `maxChars`.
 */
export function segmentForRefine(markdown: string, maxChars = REFINE_CHUNK_CHARS): RefineSegment[] {
  const segments: RefineSegment[] = []
  const lines = markdown.replace(/\r\n?/g, '\n').split('\n')
  let prose: string[] = []
  const flushProse = () => {
    for (const chunk of packParagraphs(prose.join('\n'), maxChars)) segments.push({ kind: 'text', text: chunk })
    prose = []
  }
  let i = 0
  if (lines[0] === '---') {
    const end = lines.indexOf('---', 1)
    if (end > 0) { segments.push({ kind: 'verbatim', text: lines.slice(0, end + 1).join('\n') }); i = end + 1 }
  }
  for (; i < lines.length; i++) {
    const fence = lines[i].match(/^\s{0,3}(`{3,}|~{3,})/)
    if (!fence) { prose.push(lines[i]); continue }
    flushProse()
    const close = new RegExp('^\\s{0,3}' + fence[1][0] + '{' + fence[1].length + ',}\\s*$')
    let end = i + 1
    while (end < lines.length && !close.test(lines[end])) end++
    segments.push({ kind: 'verbatim', text: lines.slice(i, end + 1).join('\n') })
    i = end
  }
  flushProse()
  return segments
}

function packParagraphs(text: string, maxChars: number): string[] {
  const pieces = text.split(/\n\s*\n/).map((p) => p.trim()).filter(Boolean).flatMap((p) => splitLong(p, maxChars))
  const chunks: string[] = []
  let current = ''
  for (const piece of pieces) {
    if (current && current.length + 2 + piece.length > maxChars) { chunks.push(current); current = '' }
    current = current ? current + '\n\n' + piece : piece
  }
  if (current) chunks.push(current)
  return chunks
}

/** A paragraph longer than a chunk splits at line breaks, then sentence ends, then hard. */
function splitLong(paragraph: string, maxChars: number): string[] {
  if (paragraph.length <= maxChars) return [paragraph]
  for (const separator of [/(?<=\n)/, /(?<=[.!?])\s+/]) {
    const parts = paragraph.split(separator).filter(Boolean)
    if (parts.length > 1) {
      const out: string[] = []
      let current = ''
      for (const part of parts) {
        if (current && current.length + part.length + 1 > maxChars) { out.push(current.trim()); current = '' }
        current += (current && !current.endsWith('\n') ? ' ' : '') + part
      }
      if (current.trim()) out.push(current.trim())
      return out.flatMap((p) => p.length > maxChars ? splitLong(p, maxChars) : [p])
    }
  }
  const out: string[] = []
  for (let at = 0; at < paragraph.length; at += maxChars) out.push(paragraph.slice(at, at + maxChars))
  return out
}

/** Strip what small models wrap their answer in: a "Here is…" line, a ```markdown fence, a title we asked them not to add. */
export function cleanModelOutput(output: string, title = ''): string {
  let text = output.trim()
  text = text.replace(/^(here(?:'s| is)|sure|certainly|okay|ok)\b[^\n]*:\s*\n+/i, '')
  const fenced = text.match(/^(`{3,}|~{3,})\s*(?:markdown|md)?\s*\n([\s\S]*?)\n\1\s*$/i)
  if (fenced) text = fenced[2]
  const heading = text.match(/^#\s+(.+)\n+/)
  if (heading && title && normalise(heading[1]) === normalise(title)) text = text.slice(heading[0].length)
  return text.trim()
}

const normalise = (s: string) => s.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '')

export type RefineReport = {
  /** Links, embeds, URLs, tags, code and numbers from the original that the refined text lost. */
  missing: string[]
  /** Share (0–1) of the original's words still present, allowing for fixed typos. */
  coverage: number
}

const PROTECTED = [
  /!?\[\[[^\]\n]+\]\]/g, // wiki links + embeds
  /https?:\/\/[^\s)>\]]+/g, // URLs
  /`[^`\n]+`/g, // inline code
  /(?<![\p{L}\p{N}_/#])#[\p{L}][\p{L}\p{N}_/-]*/gu, // #tags
  /(?<![\p{L}\p{N}.])\d+(?:[.,:/]\d+)*(?![\p{L}\p{N}])/gu, // numbers, times, dates
]

/** Below this share of the original's words, the review asks the user to check before keeping. */
export const REFINE_MIN_COVERAGE = 0.8

/** Whether the review should warn: something protected went missing, or too many words did. */
export const refineNeedsCheck = (report: RefineReport) => report.missing.length > 0 || report.coverage < REFINE_MIN_COVERAGE

/** What a refine run may have dropped — shown before the user keeps it. */
export function refineReport(original: string, refined: string): RefineReport {
  const missing = new Set<string>()
  for (const pattern of PROTECTED) {
    for (const match of original.matchAll(pattern)) {
      const token = match[0].replace(/[.,;:!?]+$/, '')
      if (token && !refined.includes(token)) missing.add(token)
    }
  }
  const words = (s: string) => (s.toLowerCase().match(/[\p{L}\p{N}']+/gu) ?? []).filter((w) => w.length >= 4)
  const source = words(original)
  if (!source.length) return { missing: [...missing], coverage: 1 }
  const target = new Set(words(refined))
  const targetList = [...target]
  let kept = 0
  for (const word of source) {
    if (target.has(word) || targetList.some((t) => Math.abs(t.length - word.length) <= 2 && t[0] === word[0] && editDistance(t, word) <= (word.length >= 6 ? 2 : 1))) kept++
  }
  return { missing: [...missing], coverage: kept / source.length }
}

function editDistance(a: string, b: string): number {
  let prev = Array.from({ length: b.length + 1 }, (_, j) => j)
  for (let i = 1; i <= a.length; i++) {
    const row = [i]
    for (let j = 1; j <= b.length; j++) row[j] = Math.min(prev[j] + 1, row[j - 1] + 1, prev[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1))
    prev = row
  }
  return prev[b.length]
}

/** Run the whole note through the model, reporting the growing result after every token. */
export async function refineMarkdown(model: RefineModel, source: string, options: { title?: string; signal: AbortSignal; onOutput: (text: string) => void }): Promise<string> {
  const segments = segmentForRefine(source)
  const parts = segments.filter((s) => s.kind === 'text').length
  const done: string[] = []
  let part = 0
  for (const segment of segments) {
    if (segment.kind === 'verbatim') { done.push(segment.text); options.onOutput(done.join('\n\n')); continue }
    part++
    let streamed = ''
    const reply = await model.complete(refineMessages(segment.text, options.title, part, parts), (delta) => {
      streamed += delta
      options.onOutput([...done, cleanModelOutput(streamed, options.title)].filter(Boolean).join('\n\n'))
    }, options.signal)
    done.push(cleanModelOutput(reply, options.title))
  }
  const result = done.filter(Boolean).join('\n\n') + '\n'
  options.onOutput(result)
  return result
}

export type RefineState =
  | { phase: 'idle' }
  | { phase: 'loading'; progress: number; text: string }
  | { phase: 'refining'; output: string }
  | { phase: 'review'; output: string; report: RefineReport }
  | { phase: 'error'; message: string }

/** One refine at a time for one note: load → stream → review. The UIs subscribe and render `state`. */
export class RefineSession {
  state: RefineState = { phase: 'idle' }
  private listeners = new Set<(state: RefineState) => void>()
  private abort?: AbortController

  constructor(private readonly model: RefineModel) {}

  subscribe(listener: (state: RefineState) => void): () => void {
    this.listeners.add(listener)
    return () => { this.listeners.delete(listener) }
  }

  get busy(): boolean { return this.state.phase === 'loading' || this.state.phase === 'refining' }

  async start(source: string, title = ''): Promise<void> {
    if (this.busy) return
    const abort = new AbortController()
    this.abort = abort
    const live = () => this.abort === abort && !abort.signal.aborted
    try {
      this.set({ phase: 'loading', progress: 0, text: 'Starting the local model…' })
      await this.model.load((p) => { if (live()) this.set({ phase: 'loading', progress: p.progress, text: p.text }) })
      if (!live()) return
      this.set({ phase: 'refining', output: '' })
      const output = await refineMarkdown(this.model, source, { title, signal: abort.signal, onOutput: (text) => { if (live()) this.set({ phase: 'refining', output: text }) } })
      if (live()) this.set({ phase: 'review', output, report: refineReport(source, output) })
    } catch (error) {
      if (live()) this.set({ phase: 'error', message: error instanceof Error ? error.message : String(error) })
    }
  }

  /** Stop a run, or close the review/error. The note is untouched either way. */
  dismiss(): void {
    this.abort?.abort()
    this.abort = undefined
    this.set({ phase: 'idle' })
  }

  private set(state: RefineState) {
    this.state = state
    for (const listener of this.listeners) listener(state)
  }
}
