// shared/notesEngine/src/knowledge.ts — the note index: literal-region mask, per-note parse
// (headings, blocks, tags, aliases, references), link resolution, embeds, rename rewriting,
// search, quick switch, attachment references, and the excerpt / markdown stripping the search
// rows show. Offsets are JavaScript's (UTF-16 code units); the Rust tests convert.
//
// Two kinds of input: the hand-written cases in cases/knowledge.json (seeded from
// knowledge.test.ts), and generated ones — strings assembled from the tokens the regular
// expressions care about, by a seeded generator, so the port is compared with the original on
// thousands of shapes nobody thought to write down. The generated inputs are written into the
// expected file next to their results, so the Rust side never has to reproduce the generator.
import {
  buildNoteIndex, embeddedContent, noteAttachmentReferences, noteExcerpt, parseNote, proseMask, quickSwitchNotes,
  renameReferences, resolveTarget, searchNotes, stripMarkdown, type NoteDocument, type NoteIndex,
} from '../../shared/notesEngine/src/knowledge'

type FileRef = { id: string; url: string }
type Vault = {
  name: string
  notes: NoteDocument[]
  resolve?: [string, string][]
  embed?: [string, string][]
  rename?: [string, string][]
  search?: string[]
  quickSwitch?: string[]
  files?: FileRef[]
}
type Excerpt = { content: string; offset: number; length?: number }
type Fuzz = {
  seed: number
  parse: { count: number; tokens: string[] }
  strip: { count: number; tokens: string[] }
  vaults: { count: number; titles: string[]; aliases: string[]; lines: string[]; renames: string[]; search: string[]; quickSwitch: string[] }
}
type Cases = { parse: string[]; strip: string[]; excerpt: Excerpt[]; vaults: Vault[]; compare: string[][]; fuzz: Fuzz }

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

function parsed(content: string): unknown {
  return { content, mask: proseMask(content), metadata: parseNote(content) }
}

function excerpt({ content, offset, length }: Excerpt): unknown {
  return { content, offset, length: length ?? null, excerpt: length === undefined ? noteExcerpt(content, offset) : noteExcerpt(content, offset, length) }
}

function resolved(index: NoteIndex, sourceId: string, target: string): unknown {
  const { note, destination, ambiguous, section } = resolveTarget(index, sourceId, target)
  return { sourceId, target, noteId: note?.id ?? null, destination: destination ?? null, ambiguous, section }
}

function vault(input: Vault): unknown {
  const index = buildNoteIndex(input.notes)
  return {
    name: input.name,
    notes: input.notes,
    files: input.files ?? [],
    metadata: Object.fromEntries(index.metadata),
    references: index.references.map(ref => ({ ...ref, targetId: ref.targetId ?? null, destination: ref.destination ?? null })),
    resolve: (input.resolve ?? []).map(([sourceId, target]) => resolved(index, sourceId, target)),
    embed: (input.embed ?? []).map(([sourceId, target]) => {
      const { note, content } = embeddedContent(index, sourceId, target)
      return { sourceId, target, noteId: note?.id ?? null, content }
    }),
    rename: (input.rename ?? []).map(([targetId, title]) => ({ targetId, title, updates: renameReferences(index, targetId, title) })),
    search: (input.search ?? []).map(query => ({
      query,
      results: searchNotes(index, query).map(({ note, offset, excerpt: text, score }) => ({ id: note.id, offset, excerpt: text, score })),
    })),
    quickSwitch: (input.quickSwitch ?? []).map(query => ({ query, ids: quickSwitchNotes(index, query).map(note => note.id) })),
    attachments: noteAttachmentReferences(input.notes, input.files ?? []),
  }
}

function generatedVaults(next: () => number, spec: Fuzz['vaults']): Vault[] {
  const pick = <T>(items: readonly T[]): T => items[Math.floor(next() * items.length)]
  return Array.from({ length: spec.count }, (_, number) => {
    const notes = Array.from({ length: 3 + Math.floor(next() * 4) }, (_, at): NoteDocument => {
      const lines: string[] = []
      if (next() < 0.4) {
        lines.push('---')
        if (next() < 0.7) lines.push(`aliases: [${pick(spec.aliases)}, ${pick(spec.aliases)}]`)
        if (next() < 0.5) lines.push('tags:', `  - ${pick(spec.aliases)}`)
        lines.push('---')
      }
      for (let count = 1 + Math.floor(next() * 7); count > 0; count--) lines.push(pick(spec.lines))
      return { id: `n${at}`, title: pick(spec.titles), content: lines.join(next() < 0.85 ? '\n' : '\n\n') }
    })
    const index = buildNoteIndex(notes)
    const targets = [...new Set(index.references.map(ref => ref.target))]
    const pairs = notes.slice(0, 2).flatMap(note => targets.map((target): [string, string] => [note.id, target]))
    return {
      name: `generated ${number}`,
      notes,
      resolve: [...pairs, ['absent', pick(spec.titles)], [notes[0].id, '']],
      embed: pairs,
      rename: notes.map((note): [string, string] => [note.id, pick(spec.renames)]),
      search: Array.from({ length: 4 }, () => pick(spec.search)),
      quickSwitch: Array.from({ length: 4 }, () => pick(spec.quickSwitch)),
      files: [{ id: 'f1', url: 'https://files.example/f1' }, { id: 'f2', url: '/local/f2.png' }],
    }
  })
}

export function knowledge(cases: Cases): unknown {
  const next = random(cases.fuzz.seed)
  const assemble = (tokens: string[]): string => {
    let text = ''
    for (let count = 1 + Math.floor(next() * 14); count > 0; count--) text += tokens[Math.floor(next() * tokens.length)]
    return text
  }
  const generatedParse = Array.from({ length: cases.fuzz.parse.count }, () => assemble(cases.fuzz.parse.tokens))
  const generatedStrip = Array.from({ length: cases.fuzz.strip.count }, () => assemble(cases.fuzz.strip.tokens))
  return {
    parse: cases.parse.map(parsed),
    generatedParse: generatedParse.map(parsed),
    strip: [...cases.strip, ...generatedStrip].map(markdown => ({ markdown, text: stripMarkdown(markdown) })),
    excerpt: [
      ...cases.excerpt,
      // Every offset of a few generated strings, at a short length, so each cut rule is hit.
      ...generatedStrip.slice(0, 40).flatMap(content =>
        Array.from({ length: Math.min(content.length + 1, 30) }, (_, offset): Excerpt => ({ content, offset, length: 8 + (offset % 9) }))),
    ].map(excerpt),
    vaults: [...cases.vaults, ...generatedVaults(next, cases.fuzz.vaults)].map(vault),
    // `localeCompare` in the generator's locale (en-US): the order search results tie-break on.
    compare: cases.compare.map(titles => [...titles].sort((a, b) => a.localeCompare(b))),
  }
}
