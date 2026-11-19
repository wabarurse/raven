import { expect, test } from "bun:test";
import { z } from "zod";
import {
  NoteIndex,
  compareTitles,
  embeddedContent,
  noteAttachmentReferences,
  noteExcerpt,
  parseNote,
  proseMask,
  quickSwitch,
  renameReferences,
  searchNotes,
  stripMarkdown,
  type Note,
} from "../../src/core/knowledge";
import { expected } from "./load";

const Doc = z.object({ id: z.string(), title: z.string(), content: z.string() });
const Parsed = z.object({ content: z.string(), mask: z.string(), metadata: z.unknown() });
const Golden = z.object({
  parse: z.array(Parsed),
  generatedParse: z.array(Parsed),
  strip: z.array(z.object({ markdown: z.string(), text: z.string() })),
  excerpt: z.array(z.object({ content: z.string(), offset: z.number(), length: z.number().nullable(), excerpt: z.string() })),
  vaults: z.array(
    z.object({
      name: z.string(),
      notes: z.array(Doc),
      files: z.array(z.object({ id: z.string(), url: z.string() })),
      metadata: z.record(z.string(), z.unknown()),
      references: z.array(z.unknown()),
      resolve: z.array(z.object({ sourceId: z.string(), target: z.string(), noteId: z.string().nullable(), destination: z.number().nullable(), ambiguous: z.boolean(), section: z.string() })),
      embed: z.array(z.object({ sourceId: z.string(), target: z.string(), noteId: z.string().nullable(), content: z.string() })),
      rename: z.array(z.object({ targetId: z.string(), title: z.string(), updates: z.array(z.object({ id: z.string(), content: z.string() })) })),
      search: z.array(z.object({ query: z.string(), results: z.array(z.object({ id: z.string(), offset: z.number(), excerpt: z.string(), score: z.number() })) })),
      quickSwitch: z.array(z.object({ query: z.string(), ids: z.array(z.string()) })),
      attachments: z.array(z.unknown()),
    }),
  ),
  compare: z.array(z.array(z.string())),
});
const golden = expected("knowledge", Golden);

function note(d: z.infer<typeof Doc>): Note {
  return { ...d, isBookmarked: false, isPublic: false, createdAt: "", updatedAt: "" };
}

function plain(value: unknown): unknown {
  return JSON.parse(JSON.stringify(value));
}

test("the note parse and mask match the TypeScript", () => {
  for (const c of [...golden.parse, ...golden.generatedParse]) {
    expect(proseMask(c.content)).toBe(c.mask);
    expect(plain(parseNote(c.content))).toEqual(plain(c.metadata));
  }
  expect(golden.generatedParse.length).toBeGreaterThan(100);
});

test("strip and excerpt match the TypeScript", () => {
  for (const c of golden.strip) {
    expect(stripMarkdown(c.markdown)).toBe(c.text);
  }
  for (const c of golden.excerpt) {
    expect(c.length === null ? noteExcerpt(c.content, c.offset) : noteExcerpt(c.content, c.offset, c.length)).toBe(c.excerpt);
  }
});

test("vaults resolve, embed, rename, search and switch as the TypeScript does", () => {
  for (const v of golden.vaults) {
    const index = new NoteIndex(v.notes.map(note));
    const metadata: Record<string, unknown> = {};
    v.notes.forEach((n) => {
      metadata[n.id] = index.metadata(n.id);
    });
    expect(plain(metadata)).toEqual(plain(v.metadata));
    expect(plain(index.references().map((r) => ({ ...r, targetId: r.targetId ?? null, destination: r.destination ?? null })))).toEqual(plain(v.references));
    for (const r of v.resolve) {
      const got = index.resolveTarget(r.sourceId, r.target);
      expect({ noteId: got.note?.id ?? null, destination: got.destination, ambiguous: got.ambiguous, section: got.section }).toEqual({
        noteId: r.noteId,
        destination: r.destination,
        ambiguous: r.ambiguous,
        section: r.section,
      });
    }
    for (const e of v.embed) {
      const got = embeddedContent(index, e.sourceId, e.target);
      expect({ noteId: got.note?.id ?? null, content: got.content }).toEqual({ noteId: e.noteId, content: e.content });
    }
    for (const r of v.rename) {
      expect(renameReferences(index, r.targetId, r.title)).toEqual(r.updates);
    }
    for (const s of v.search) {
      expect(searchNotes(index, s.query).map((h) => ({ id: index.note(h.position).id, offset: h.offset, excerpt: h.excerpt, score: h.score }))).toEqual(s.results);
    }
    for (const q of v.quickSwitch) {
      expect(quickSwitch(index, q.query).map((p) => index.note(p).id)).toEqual(q.ids);
    }
    expect(plain(noteAttachmentReferences(v.notes, v.files))).toEqual(plain(v.attachments));
  }
});

test("titles sort as the generator's localeCompare does", () => {
  for (const titles of golden.compare) {
    expect([...titles].sort(compareTitles)).toEqual(titles);
  }
});
