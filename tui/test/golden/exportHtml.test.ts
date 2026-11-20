import { expect, test } from "bun:test";
import { z } from "zod";
import { buildNoteHtml, markdownToHtml } from "../../src/core/export/html";
import { sanitizeFileName } from "../../src/core/export/name";
import { NoteIndex } from "../../src/core/knowledge";
import { expected } from "./load";

const Doc = z.object({ id: z.string(), title: z.string(), content: z.string() });
const Golden = z.object({
  markdown: z.array(z.object({ md: z.string(), notes: z.array(Doc), sourceId: z.string(), html: z.string().optional(), throws: z.string().optional() })),
  documents: z.array(z.object({ note: Doc, notes: z.array(Doc), html: z.string() })),
  fileNames: z.array(z.object({ name: z.string(), fileName: z.string() })),
});
const golden = expected("exportHtml", Golden);

function index(notes: z.infer<typeof Doc>[]): NoteIndex {
  return new NoteIndex(notes.map((n) => ({ ...n, isBookmarked: false, isPublic: false, createdAt: "", updatedAt: "" })));
}

test("markdown to html writes what the typescript writes", () => {
  expect(golden.markdown.length).toBeGreaterThan(3000);
  const failures: string[] = [];
  let thrown = 0;
  for (const c of golden.markdown) {
    if (c.throws !== undefined) {
      thrown += 1;
      continue;
    }
    const html = markdownToHtml(c.md, index(c.notes), c.sourceId, []);
    if (html !== c.html) {
      failures.push(`${JSON.stringify(c.md)}\n  got ${JSON.stringify(html)}\n want ${JSON.stringify(c.html)}`);
    }
  }
  expect(thrown * 100).toBeLessThan(golden.markdown.length);
  expect(failures.slice(0, 5)).toEqual([]);
});

test("build note html writes the same document", () => {
  for (const c of golden.documents) {
    expect(buildNoteHtml(c.note.id, c.note.title, c.note.content, index(c.notes))).toBe(c.html);
  }
});

test("sanitize file name matches", () => {
  for (const c of golden.fileNames) {
    expect(sanitizeFileName(c.name)).toBe(c.fileName);
  }
  expect(sanitizeFileName(`x${"\u{1f600}".repeat(40)}`)).toBe(`x${"\u{1f600}".repeat(39)}`);
});

test("math keeps its source", () => {
  expect(markdownToHtml("Inline $E=mc^2$.\n\n$$\na < b\n$$", index([]), "", [])).toBe("<p>Inline <code>$E=mc^2$</code>.</p>\n<code>$$a &lt; b$$</code>");
});
