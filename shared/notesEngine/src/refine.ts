// WAB-248 "Refine": a local LLM rewrites a note's rough text as clean,
// structured markdown — same content, spelling and grammar fixed. Everything
// here is framework- and platform-free: the model itself comes in through the
// `RefineModel` adapter (desktop runs Gemma on WebGPU, see v1's
// lib/refine/webLlmModel.ts), and `RefineManager` — the model's install state
// plus a background queue of refines, one per note — is what both UIs
// (React v1, Svelte v2) render.

export type ChatMessage = { role: 'user' | 'assistant'; content: string }
export type RefineLoadProgress = { progress: number; text: string }

/** The one door to the model. Implementations keep it loaded between runs. */
export interface RefineModel {
  /** Whether the weights are already on this device (no download needed). */
  isInstalled(): Promise<boolean>
  /** Download the weights if needed and start the model; resolves once it can generate. */
  load(onProgress: (progress: RefineLoadProgress) => void): Promise<void>
  /** Unload the model and delete its weights from this device. */
  remove(): Promise<void>
  /** Stream one completion. Resolves with the whole reply; rejects with an AbortError when `signal` fires. */
  complete(messages: ChatMessage[], onDelta: (delta: string) => void, signal: AbortSignal, options?: { temperature?: number }): Promise<string>
}

/** A model resolved on every call — lets tests swap the real one after startup. */
export function lazyModel(get: () => RefineModel): RefineModel {
  return {
    isInstalled: () => get().isInstalled(),
    load: (onProgress) => get().load(onProgress),
    remove: () => get().remove(),
    complete: (messages, onDelta, signal, options) => get().complete(messages, onDelta, signal, options),
  }
}

/** What Settings and the first-run prompt show: the local model's install state. */
export const REFINE_MODEL_NAME = 'Gemma 2 2B'
export const REFINE_MODEL_SIZE = '1.5 GB'

/** A highlighted piece shorter than this gives the model too little: it invents a document around it. */
export const REFINE_MIN_SELECTION = 40

/** Characters of note text per request. Gemma's window is 4k tokens and the reply is about as long as the input. */
export const REFINE_CHUNK_CHARS = 3000

// Gemma has no system role, so the instructions lead the user turn. The
// user's call: tell it to organize the notes into well-structured Markdown,
// hand it the Markdown it can use, and let it choose. One guardrail line
// ("use only what is in the notes") — without it every model tested padded
// notes with advice of its own. Never name the note's title here: it made
// Gemma echo the note back unedited under it. What it still gets wrong —
// template placeholders, padding, no structure, echoes — refineChunk's retry
// and polishMarkdown catch.
const MARKDOWN_RULES = 'Markdown you can use: "## " and "### " headings, paragraphs, "- " bullets, "1. " numbered lists, "- [ ] " to-dos, **bold**, "> " quotes, "---" between sections, | tables |, \`code\`, [text](url), and [[wiki links]] as they are.'

/** Notes this short are a line or two: the model pads them into an essay unless told not to. */
const SHORT_TEXT_CHARS = 400

// Gemma has no system role, so the instructions lead the user turn. Kept short
// on purpose — a small model drowns in rules (measured: a compact prompt scored
// the same as a long one, 0.87 vs 0.91 words kept, same invention rate). The
// casing, separators, stray links and invented padding are fixed afterwards by
// restoreCasing / polishMarkdown / refineChunk's retry, not by asking.
function instructions(part: number, parts: number, selection: boolean, short: boolean): string {
  // A highlighted piece sits inside a note, so it gets bullets, never headings. Asking it to
  // "organize" the piece left it as one paragraph (or a paragraph with a title on top); asking it
  // to break the piece into its points restructures every time — measured on three selections.
  if (selection) {
    return `Break this piece of a note into its separate points and write each as a "- " bullet ("- [ ] " if it is something to do). Fix spelling, keep every detail, add nothing. Do not write a heading or any sentence of your own.

Reply with only the Markdown.

Text:
`
  }
  const rest = parts > 1 ? ` This is part ${part} of ${parts} of one note; organize just this part.` : ''
  const brief = short ? ' The notes are short, so keep your answer about as short: do not expand them.' : ''
  return `Organize these notes into a well-structured, easy-to-read Markdown document. Group related ideas, structure them however works best, and fix spelling. Use only what is in the notes.${brief}${rest}

${MARKDOWN_RULES}

Reply with only the Markdown.

Notes:
`
}

export function refineMessages(text: string, part = 1, parts = 1, selection = false): ChatMessage[] {
  return [{ role: 'user', content: instructions(part, parts, selection, text.length < SHORT_TEXT_CHARS) + text }]
}

/**
 * Pass one: spelling and grammar only. Gemma can proofread or restructure, not
 * both — asked to do both it bullets the note and leaves every typo (measured:
 * 0 of 11 fixed, against 11 of 11 when the two jobs are separate).
 */
export function proofreadMessages(text: string): ChatMessage[] {
  return [{ role: 'user', content: 'Rewrite this text with correct spelling and grammar. Keep every word and detail otherwise — do not shorten it, do not add anything, do not reformat it.\n\nReply with only the corrected text.\n\nText:\n' + text }]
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

/**
 * Make the model's markdown consistent: a line that is only bold text is a
 * heading it did not mark as one, so is a short "Label:" line right above a
 * list, a `---` separator goes between main (`## `) sections (none inside a selection), `*`/`+` bullets become `-`, a `# ` title
 * (the note already has one) steps down to `## `, empty headings go, and a
 * [[wiki link]] the author never wrote is unwrapped to plain text.
 */
export function polishMarkdown(markdown: string, source = '', selection = false): string {
  const sourceHasH1 = /^# /m.test(source)
  let seenH2 = false
  const lines: string[] = []
  let fence = false
  const all = markdown.split('\n')
  const nextLine = (at: number) => all.slice(at + 1).find((l) => l.trim()) ?? ''
  for (const [at, raw] of all.entries()) {
    let line = raw.replace(/\s+$/, '')
    if (/^\s*(`{3,}|~{3,})/.test(line)) fence = !fence
    if (!fence) {
      if (/^#{1,6}\s*$/.test(line)) continue
      // An empty list item ("- " with nothing after it) is leftover scaffolding.
      if (/^\s*([-*+]|\d+[.)])(\s+\[[ x]\])?\s*$/.test(line)) continue
      // Separators are ours to place (below): the model scatters them, stacks them, and a "---"
      // right under a line of text would turn that line into a heading.
      if (/^\s*(-{3,}|\*{3,}|_{3,})\s*$/.test(line)) continue
      line = line.replace(/^(#{1,6})\s{2,}/, '$1 ')
      if (/^#{1,6} /.test(line)) line = line.replace(/\s*:$/, '')
      // A heading inside a highlighted piece would cut the note in half: keep the words, drop the rank.
      if (selection && /^#{1,6} /.test(line)) line = '**' + line.replace(/^#{1,6}\s+/, '') + '**'
      if (!sourceHasH1 && /^# /.test(line)) line = '#' + line
      // A bold-only or "Label:" line is a heading the model did not mark as one — but not inside a
      // selection, which gets no headings at all.
      const label = !selection && /^[^\s#>*\-|`][^:]{0,40}:$/.test(line) && /^\s*([-*+] |\d+\. )/.test(nextLine(at)) ? line : null
      const bold = selection ? null : line.match(/^\*\*([^*]+?)\*\*:?$/) ?? line.match(/^\*\*([^*]+?):\*\*$/) ?? (label ? [label, label.slice(0, -1)] : null)
      if (bold) line = (seenH2 ? '### ' : '## ') + bold[1].replace(/:$/, '').trim()
      if (/^## /.test(line)) {
        // A separator between main sections (blank lines around it, or "---" under text is a setext heading).
        if (seenH2 && lines.filter((l) => l.trim()).at(-1) !== '---') lines.push('', '---', '')
        seenH2 = true
      }
      line = line.replace(/^(\s*)[*+] (?!\[)/, '$1- ').replace(/^(\s*)[*+] \[/, '$1- [')
      line = line.replace(/(!?)\[\[([^\]\n]+)\]\]/g, (link, bang, target) => source.includes(link) ? link : bang ? link : target)
      // A [text](url) the author never wrote is the model's invention: keep the words, drop the link.
      line = line.replace(/\[([^\]\n]+)\]\((https?:\/\/[^)\s]+)\)/g, (link, text, url) => source.includes(url) ? link : text)
    }
    lines.push(line)
  }
  return tightenBlankLines(dropEmptyHeadings(lines)).join('\n').replace(/^(\s*---\s*\n)+/, '').trim()
}

/** A plain paragraph line: not a heading, list item, quote, table row, separator or code fence. */
const isParagraphLine = (line: string) => !!line.trim() && !/^\s*(#{1,6} |[-*+] |\d+[.)] |>|\||---\s*$|`{3,}|~{3,})/.test(line)

/**
 * The editor's live view shows every blank line as an empty line, and the
 * model puts one after every heading, between list items and around every
 * separator. Keep a blank line only where Markdown needs one: before a
 * paragraph that follows a paragraph, list, quote or table (it would join
 * them), and before a separator or table that follows a paragraph (a "---"
 * right under a paragraph would make that paragraph a heading).
 */
function tightenBlankLines(lines: string[]): string[] {
  const out: string[] = []
  let fence = false
  for (const [at, line] of lines.entries()) {
    if (/^\s*(`{3,}|~{3,})/.test(line)) fence = !fence
    if (fence || line.trim()) { out.push(line); continue }
    const prev = out.filter((l) => l.trim()).at(-1)
    const next = lines.slice(at + 1).find((l) => l.trim())
    if (prev === undefined || next === undefined || out.at(-1)?.trim() === '') continue
    // A paragraph after anything but a heading or separator would otherwise be swallowed by it
    // (a list item's or quote's lazy continuation, a table row, the previous paragraph).
    const opensBlock = !/^\s*(#{1,6} |---\s*$)/.test(prev)
    if ((isParagraphLine(next) && opensBlock) || (isParagraphLine(prev) && /^\s*(---\s*$|\|)/.test(next))) out.push('')
  }
  return out
}

/** A heading with nothing under it — only a same-or-higher heading, a separator or the end follows — goes, with its separator. */
function dropEmptyHeadings(lines: string[]): string[] {
  const out = [...lines]
  const level = (line: string) => line.match(/^(#{1,6}) /)?.[1].length
  for (let at = out.length - 1; at >= 0; at--) {
    const own = level(out[at])
    if (!own) continue
    const next = out.slice(at + 1).find((line) => line.trim() && line !== '---')
    const nextLevel = next === undefined ? 0 : level(next)
    if (next === undefined || (nextLevel && nextLevel <= own)) out.splice(at, 1)
  }
  // A separator only between two sections: none at the start, the end, or twice in a row.
  const kept: string[] = []
  for (const line of out) {
    if (line === '---' && (!kept.some((l) => l.trim()) || kept.filter((l) => l.trim()).at(-1) === '---')) continue
    kept.push(line)
  }
  while (kept.length && (!kept.at(-1)!.trim() || kept.at(-1) === '---')) kept.pop()
  return kept
}

/**
 * The author writes in lowercase, so the model's "Things That Help" and its
 * invented "## Action Items" read as someone else's note. When the note is
 * written in lowercase — most of its sentences start with one — every
 * capitalized word in the answer goes back to lowercase, except the ones the
 * author capitalized themselves (Dana, Slack) and acronyms (PDF, SOC2).
 * `style` comes from the whole note, not the chunk being refined — a note that
 * already holds refined, capitalized text would otherwise read as sentence case.
 */
export function restoreCasing(markdown: string, source: string, style = lowercaseStyle(source)): string {
  const words = (text: string) => text.match(/[\p{L}][\p{L}\p{N}']*/gu) ?? []
  const sourceWords = words(source)
  if (sourceWords.length < 6) return markdown
  // How the author writes each word (their first spelling wins: "jev", not the model's "jEv").
  // A capital at the start of a sentence is not proof they capitalize that word — notes that were
  // refined before are full of those — so those spellings only count if nothing else is known.
  const asWritten = new Map<string, string>()
  for (const [word, sentenceStart] of sourceWordsInContext(source)) {
    const key = word.toLowerCase()
    const capital = word[0] !== word[0].toLowerCase()
    if (capital && sentenceStart && !asWritten.has(key)) continue // wait for a better example
    if (!asWritten.has(key) || (capital && !sentenceStart)) asWritten.set(key, word)
  }
  for (const word of sourceWords) if (!asWritten.has(word.toLowerCase())) asWritten.set(word.toLowerCase(), word.toLowerCase())
  const sentenceCase = (word: string) => word[0].toUpperCase() + word.slice(1)
  return markdown.replace(/[\p{L}][\p{L}\p{N}']*/gu, (word) => {
    const mine = asWritten.get(word.toLowerCase())
    if (mine === word) return word
    if (mine) {
      // In a lowercase note the author's spelling always wins. In a sentence-case note only
      // odd casing does ("jEv" for their "jev"), since starting a sentence with a capital is theirs.
      if (style || (word !== sentenceCase(mine) && word !== mine.toUpperCase())) return mine
      return word
    }
    if (!style) return word
    const acronym = word.length > 1 && word === word.toUpperCase()
    return acronym || word[0] === word[0].toLowerCase() ? word : word[0].toLowerCase() + word.slice(1)
  })
}

/** Every word of the note, with whether it starts a sentence (or a list item, heading, line). */
function* sourceWordsInContext(source: string): Generator<[word: string, sentenceStart: boolean]> {
  for (const line of source.split('\n')) {
    const body = line.replace(/^\s*(?:[-*+]\s+(?:\[[ x]\]\s+)?|\d+[.)]\s+|#{1,6}\s+|>\s*)?/, '')
    let start = true
    for (const match of body.matchAll(/([\p{L}][\p{L}\p{N}']*)([^\p{L}\p{N}]*)/gu)) {
      yield [match[1], start]
      start = /[.!?:]/.test(match[2] ?? '')
    }
  }
}

/** Does the author write in lowercase? Most of their sentences start with a lowercase letter. */
export function lowercaseStyle(source: string): boolean {
  const starts = source.split(/(?:[.!?]\s+|\n+)/).map((sentence) => sentence.trim().match(/[\p{L}]/u)?.[0]).filter((letter): letter is string => !!letter)
  if (!starts.length) return false
  return starts.filter((letter) => letter === letter.toLowerCase()).length >= starts.length / 2
}

/** Block markdown (a list, heading, quote, table) has to start its own line, or it reads as part of the line before. */
export const startsBlock = (markdown: string) => /^\s*(#{1,6} |[-*+] |\d+[.)] |>|\||---)/.test(markdown)

/** Headings, lists or a table — something that makes the note scannable. */
export const hasStructure = (markdown: string) => /^(#{2,6} |\s*[-*+] |\s*\d+\. |\|)/m.test(markdown)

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
  /\b[A-Za-z][A-Za-z0-9]*_[A-Za-z0-9]{8,}\b/g, // keys and ids (vcp_…, prj_…, team_…)
]

/**
 * Below this share of the original's words, the review asks the user to check
 * before keeping. Low on purpose: rewording is welcome, only a gutted note is not.
 */
export const REFINE_MIN_COVERAGE = 0.6

/** The line the "Refined" bar shows when something may have gone missing. */
export function refineSummary(report: RefineReport): string {
  if (report.missing.length) return `${report.missing.length} item${report.missing.length === 1 ? '' : 's'} may be missing: ${report.missing.slice(0, 3).join(', ')}${report.missing.length > 3 ? '…' : ''}`
  const kept = Math.round(report.coverage * 100)
  return report.coverage >= REFINE_MIN_COVERAGE ? 'Organized · spelling fixed · links and numbers kept' : `Only ${kept}% of the original wording is left — check nothing important was lost`
}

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

/**
 * Share (0–1) of the original's 6-word runs that appear verbatim — casing and
 * typos included — in the output. A model that echoes rough notes back
 * unedited scores near 1; a real edit fixes capitals and spelling as it goes.
 */
export function copiedShare(original: string, output: string): number {
  const words = original.split(/\s+/).filter(Boolean)
  if (words.length < 12) return 0
  const flat = output.replace(/\s+/g, ' ')
  let runs = 0, copied = 0
  for (let at = 0; at + 6 <= words.length; at += 3) { runs++; if (flat.includes(words.slice(at, at + 6).join(' '))) copied++ }
  return runs ? copied / runs : 0
}
/**
 * Signs the model made things up instead of organizing: template placeholders
 * ("[Insert stats here]", "[Total Runs]") the author never wrote, or an answer
 * far longer than the note (padding, examples, advice).
 */
export function inventedContent(original: string, output: string): boolean {
  // A bare link the author never wrote (Gemma likes example.com). A linked phrase is unwrapped in polishMarkdown instead.
  const links = (output.match(/https?:\/\/[^\s)>\]]+/g) ?? []).filter((link) => !original.includes(link))
  if (links.length) return true
  const placeholders = (output.match(/\[(?:insert|add|your|example|todo|tbd)[^\]\n]*\]|\[[A-Z][A-Za-z ]{2,30}\](?!\()/gi) ?? []).filter((p) => !original.includes(p))
  const words = (s: string) => s.split(/\s+/).filter((w) => /[\p{L}\p{N}]/u.test(w)).length
  const source = words(original)
  // Structure costs words, so only a real essay around the note counts as invented.
  return placeholders.length > 0 || (source >= 8 && words(output) > Math.max(3 * source, source + 60))
}

/** Above this share copied verbatim, the answer is an echo, not an edit. */
const ECHO_SHARE = 0.6

/** A chunk this long that comes back as plain paragraphs was not refined — try again. */
const STRUCTURE_MIN_CHARS = 120
/** Below this share of a chunk's words kept, the first answer gets a second try (whole sentences went missing). */
const RETRY_COVERAGE = 0.75

/**
 * One chunk through the model. Small models vary run to run, so an answer with
 * no structure, missing content, an echo of the note or invented content gets
 * one more try at a higher temperature, and the better of the two is kept.
 * Only the first try is streamed to the screen.
 */
/** Pass one, guarded: a proofread that drops content or invents is thrown away and the original stands. */
async function proofread(model: RefineModel, text: string, signal: AbortSignal): Promise<string> {
  const reply = cleanModelOutput(await model.complete(proofreadMessages(text), () => {}, signal, { temperature: 0.1 }))
  const report = refineReport(text, reply)
  const safe = reply.trim() && report.missing.length === 0 && report.coverage >= RETRY_COVERAGE && !inventedContent(text, reply)
  return safe ? reply : text
}

async function refineChunk(model: RefineModel, text: string, original: string, messages: ChatMessage[], title: string | undefined, style: boolean, selection: boolean, signal: AbortSignal, onText: (text: string) => void): Promise<string> {
  const attempt = async (temperature: number, show = true) => {
    let streamed = ''
    const reply = await model.complete(messages, (delta) => { streamed += delta; if (show) onText(restoreCasing(polishMarkdown(cleanModelOutput(streamed, title), original, selection), original, style)) }, signal, { temperature })
    const output = restoreCasing(polishMarkdown(cleanModelOutput(reply, title), original, selection), original, style)
    const report = refineReport(original, output)
    const structured = hasStructure(output) || text.length < STRUCTURE_MIN_CHARS
    const echo = copiedShare(text, output) > ECHO_SHARE
    const invented = inventedContent(original, output)
    return { output, structured, echo, invented, coverage: report.coverage, score: (structured ? 1 : 0) - (echo ? 0.5 : 0) - (invented ? 0.7 : 0) + report.coverage - report.missing.length * 0.05 }
  }
  const first = await attempt(0.2)
  if (first.structured && !first.echo && !first.invented && first.coverage >= RETRY_COVERAGE) return first.output
  // The second try is not streamed: the first answer stays on screen, so the text is not written out twice.
  const second = await attempt(0.6, false)
  const best = second.score > first.score ? second : first
  // Both tries invented a document around it (a one-line note invites that): keep what the author wrote.
  // An echo is only a retry trigger, never a reason to drop an answer — a faithful rewrite keeps a lot of the wording.
  const output = first.invented && second.invented ? text : best.output
  onText(output)
  return output
}

/** Run the whole note through the model, reporting the growing result after every token. */
export async function refineMarkdown(model: RefineModel, source: string, options: { title?: string; selection?: boolean; signal: AbortSignal; onOutput?: (text: string) => void }): Promise<string> {
  const segments = segmentForRefine(source)
  const parts = segments.filter((s) => s.kind === 'text').length
  const style = lowercaseStyle(source)
  const done: string[] = []
  let part = 0
  let kept = 0
  for (const segment of segments) {
    if (segment.kind === 'verbatim') { done.push(segment.text); options.onOutput?.(done.join('\n\n')); continue }
    part++
    // Two passes: spelling and grammar first, then structure. One pass does one or the other.
    const corrected = await proofread(model, segment.text, options.signal)
    const messages = refineMessages(corrected, part, parts, options.selection)
    const output = await refineChunk(model, corrected, segment.text, messages, options.title, style, !!options.selection, options.signal, (text) => options.onOutput?.([...done, text].filter(Boolean).join('\n\n')))
    if (output === segment.text || output === corrected) kept++
    done.push(output)
  }
  if (parts > 0 && kept === parts) throw new Error('Nothing to organize here — the note is unchanged.')
  const result = done.filter(Boolean).join('\n\n') + '\n'
  options.onOutput?.(result)
  return result
}

export type RefineState =
  | { phase: 'queued' }
  | { phase: 'loading'; progress: number; text: string }
  | { phase: 'refining' }
  /** Finished; written into the note the next time it is on screen. */
  | { phase: 'review'; output: string; report: RefineReport }
  /** Written into the note; Revert puts `before` back over `range`. */
  | { phase: 'applied'; before: string; range: RefineRange; report: RefineReport }
  | { phase: 'error'; message: string }

/**
 * One note's refine. It lives in the manager, not in a screen, so it keeps
 * going while you work elsewhere; the result lands in the note as soon as the
 * note is on screen (no Keep step), with Revert available until dismissed.
 */
/** The part of the note being refined: a highlighted range, or the whole note. */
export type RefineRange = { from: number; to: number }

export type RefineJob = { noteId: string; title: string; source: string; range?: RefineRange; state: RefineState }

export type ModelStatus =
  | { state: 'checking' }
  | { state: 'missing' }
  | { state: 'installing'; progress: number; text: string }
  | { state: 'ready' }
  | { state: 'error'; message: string }

export type RefineSnapshot = { model: ModelStatus; jobs: Readonly<Record<string, RefineJob>> }

/** One line for Settings and the first-run prompt. */
export function describeModel(status: ModelStatus): string {
  switch (status.state) {
    case 'checking': return 'Checking…'
    case 'missing': return `Not installed · ${REFINE_MODEL_SIZE} download`
    case 'installing': return status.text || `Downloading · ${Math.round(status.progress * 100)}%`
    case 'ready': return 'Installed · runs on this device'
    case 'error': return 'Could not install: ' + status.message
  }
}

export const isRefineBusy = (job: RefineJob | undefined) => !!job && (job.state.phase === 'queued' || job.state.phase === 'loading' || job.state.phase === 'refining')

const message = (error: unknown) => error instanceof Error ? error.message : String(error)

/**
 * The app's one refine engine: whether the model is installed (Settings, the
 * first-run prompt) and a queue of refines keyed by note. Jobs run one at a
 * time (one model) in the background; a finished job waits in `review` until
 * the user keeps or discards it. `snapshot` is replaced on every change, so
 * React's useSyncExternalStore and Svelte can both watch it cheaply.
 */
export class RefineManager {
  snapshot: RefineSnapshot = { model: { state: 'checking' }, jobs: {} }
  private listeners = new Set<(snapshot: RefineSnapshot) => void>()
  private aborts = new Map<string, AbortController>()
  private installing?: Promise<void>
  private running = false

  constructor(private readonly model: RefineModel) {}

  subscribe(listener: (snapshot: RefineSnapshot) => void): () => void {
    this.listeners.add(listener)
    return () => { this.listeners.delete(listener) }
  }

  job(noteId: string): RefineJob | undefined { return this.snapshot.jobs[noteId] }

  /** Ask the model whether its weights are on this device. */
  async checkModel(): Promise<void> {
    if (this.snapshot.model.state === 'installing' || this.snapshot.model.state === 'ready') return
    try { this.setModel((await this.model.isInstalled()) ? { state: 'ready' } : { state: 'missing' }) } catch (error) { this.setModel({ state: 'error', message: message(error) }) }
  }

  /** Download (if needed) and start the model. Concurrent callers share one install. */
  install(): Promise<void> {
    this.installing ??= (async () => {
      this.setModel({ state: 'installing', progress: 0, text: `Downloading ${REFINE_MODEL_NAME}…` })
      try {
        await this.model.load((p) => { if (this.snapshot.model.state === 'installing') this.setModel({ state: 'installing', progress: p.progress, text: p.text }) })
        this.setModel({ state: 'ready' })
      } catch (error) {
        this.setModel({ state: 'error', message: message(error) })
        throw error
      } finally {
        this.installing = undefined
      }
    })()
    return this.installing
  }

  /** Delete the weights from this device; Refine downloads them again next time. */
  async remove(): Promise<void> {
    for (const job of Object.values(this.snapshot.jobs)) if (isRefineBusy(job)) this.dismiss(job.noteId)
    await this.model.remove()
    this.setModel({ state: 'missing' })
  }

  /** Queue a refine of this note's text. A note already refining (or awaiting review) is left alone. */
  refine(noteId: string, source: string, title = '', range?: RefineRange): void {
    if (this.snapshot.jobs[noteId]) return
    this.setJob({ noteId, title, source, range, state: { phase: 'queued' } })
    void this.pump()
  }

  /** The finished refine was written into the note; remember what it replaced for Revert. */
  applied(noteId: string, before: string, range: RefineRange): void {
    const job = this.snapshot.jobs[noteId]
    if (job?.state.phase === 'review') this.setJob({ ...job, state: { phase: 'applied', before, range, report: job.state.report } })
  }

  /** Cancel a note's refine, or close its review/error. The note is untouched either way. */
  dismiss(noteId: string): void {
    this.aborts.get(noteId)?.abort()
    this.aborts.delete(noteId)
    const { [noteId]: _gone, ...jobs } = this.snapshot.jobs
    this.set({ ...this.snapshot, jobs })
  }

  private async pump(): Promise<void> {
    if (this.running) return
    this.running = true
    try {
      for (;;) {
        const next = Object.values(this.snapshot.jobs).find((job) => job.state.phase === 'queued')
        if (!next) return
        await this.run(next)
      }
    } finally {
      this.running = false
    }
  }

  private async run(job: RefineJob): Promise<void> {
    const abort = new AbortController()
    this.aborts.set(job.noteId, abort)
    const live = () => !abort.signal.aborted && this.snapshot.jobs[job.noteId]?.source === job.source
    const update = (state: RefineState) => { if (live()) this.setJob({ ...job, state }) }
    try {
      if (this.snapshot.model.state !== 'ready') {
        update({ phase: 'loading', progress: 0, text: 'Starting the local model…' })
        // Mirror the install's progress onto the job (only when the model changed, not on our own job updates).
        let seen: ModelStatus = this.snapshot.model
        const unwatch = this.subscribe((s) => {
          if (s.model === seen) return
          seen = s.model
          if (s.model.state === 'installing') update({ phase: 'loading', progress: s.model.progress, text: s.model.text })
        })
        try { await this.install() } finally { unwatch() }
      } else {
        // Installed but maybe not loaded yet (fresh launch): loading from disk takes a few seconds.
        update({ phase: 'loading', progress: 0, text: `Starting ${REFINE_MODEL_NAME}…` })
        await this.model.load((p) => update({ phase: 'loading', progress: p.progress, text: p.text }))
      }
      if (!live()) return
      update({ phase: 'refining' })
      const output = await refineMarkdown(this.model, job.source, { title: job.title, selection: !!job.range, signal: abort.signal })
      update({ phase: 'review', output, report: refineReport(job.source, output) })
    } catch (error) {
      update({ phase: 'error', message: message(error) })
    } finally {
      if (this.aborts.get(job.noteId) === abort) this.aborts.delete(job.noteId)
    }
  }

  private setModel(model: ModelStatus) { this.set({ ...this.snapshot, model }) }
  private setJob(job: RefineJob) { this.set({ ...this.snapshot, jobs: { ...this.snapshot.jobs, [job.noteId]: job } }) }
  private set(snapshot: RefineSnapshot) {
    this.snapshot = snapshot
    for (const listener of this.listeners) listener(snapshot)
  }
}
