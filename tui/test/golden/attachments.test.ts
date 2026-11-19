import { expect, test } from "bun:test";
import { z } from "zod";
import {
  MAX_VIDEO_BYTES,
  attachmentId,
  attachmentKind,
  attachmentLink,
  attachmentMarkdown,
  attachmentPosition,
  embedFileId,
  embedKind,
  embedName,
  embedsIn,
  formatEmbedAlt,
  inferredMime,
  parseEmbedAlt,
  stableFileUrl,
  stableThumbnailUrl,
  withEmbedSize,
  validFileName,
  uploadFailed,
  VIDEO_TOO_LARGE,
} from "../../src/core/attachments";
import { expected } from "./load";

const N = z.number().nullable();
const Pos = z.object({ page: z.number(), selection: z.tuple([z.number(), z.number()]).optional(), text: z.string().optional() });
const Golden = z.object({
  constants: z.object({ MAX_VIDEO_BYTES: z.number() }),
  types: z.array(z.object({ name: z.string(), mime: z.string(), inferred: z.string(), kind: z.string().nullable() })),
  alts: z.array(z.object({ alt: z.string(), label: z.string(), width: N, height: N })),
  formats: z.array(z.object({ label: z.string(), width: N, height: N, alt: z.string() })),
  resizes: z.array(z.object({ markdown: z.string(), width: N, height: N, resized: z.string() })),
  urls: z.array(z.object({ url: z.string(), id: z.string().nullable(), position: Pos })),
  ids: z.array(z.object({ base: z.string(), id: z.string(), file: z.string(), thumbnail: z.string() })),
  links: z.array(z.object({ src: z.string(), label: z.string(), position: Pos.nullable(), link: z.string() })),
  files: z.array(z.object({ name: z.string(), url: z.string(), mimeType: z.string(), markdown: z.string() })),
});
const golden = expected("attachments", Golden);

test("kinds and mime types match the TypeScript", () => {
  expect(golden.constants.MAX_VIDEO_BYTES).toBe(MAX_VIDEO_BYTES);
  for (const r of golden.types) {
    expect(inferredMime(r.name, r.mime)).toBe(r.inferred);
    expect(attachmentKind(r.mime, r.name)).toBe(r.kind === null ? null : r.kind === "image" ? "image" : r.kind === "video" ? "video" : "pdf");
  }
});

test("embed sizes match the TypeScript", () => {
  for (const r of golden.alts) {
    expect(parseEmbedAlt(r.alt)).toEqual({ label: r.label, width: r.width, height: r.height });
  }
  for (const r of golden.formats) {
    expect(formatEmbedAlt(r.label, r.width, r.height)).toBe(r.alt);
  }
  for (const r of golden.resizes) {
    expect(withEmbedSize(r.markdown, r.width, r.height)).toBe(r.resized);
  }
});

test("ids and positions match the TypeScript", () => {
  for (const r of golden.urls) {
    expect(attachmentId(r.url)).toBe(r.id);
    const p = attachmentPosition(r.url);
    expect(p.page).toBe(r.position.page);
    expect(p.selection).toEqual(r.position.selection ?? null);
    expect(p.text).toBe(r.position.text ?? null);
  }
  for (const r of golden.ids) {
    expect(stableFileUrl(r.base, r.id)).toBe(r.file);
    expect(stableThumbnailUrl(r.base, r.id)).toBe(r.thumbnail);
  }
});

test("links and markdown match the TypeScript", () => {
  for (const r of golden.links) {
    const p = r.position === null ? null : { page: r.position.page, selection: r.position.selection ?? null, text: r.position.text ?? null };
    expect(attachmentLink(r.src, r.label, p)).toBe(r.link);
  }
  for (const r of golden.files) {
    expect(attachmentMarkdown(r.name, r.url, r.mimeType)).toBe(r.markdown);
  }
});

test("the embeds of a line are found with their parts", () => {
  const line = 'see ![cat|300](http://h/api/files/abc/content) and ![📄 r.pdf|400x600](u "open:u") \\![no](x)';
  const embeds = embedsIn(line);
  expect(embeds.length).toBe(2);
  const [a, b] = embeds;
  if (a === undefined || b === undefined) {
    return;
  }
  expect(line.slice(a.start, a.end)).toBe("![cat|300](http://h/api/files/abc/content)");
  expect([embedName(a), embedFileId(a), embedKind(a)]).toEqual(["cat", "abc", "image"]);
  expect([embedName(b), embedKind(b)]).toEqual(["r.pdf", "pdf"]);
  expect(embedKind(embedsIn('![v](u "video")')[0] ?? a)).toBe("video");
  expect(embedsIn("![broken](x")).toEqual([]);
});

test("file names are trimmed and checked", () => {
  expect(validFileName("  Renamed report ")).toEqual({ ok: true, data: "Renamed report" });
  for (const bad of ["", "   ", "a/b", "a\\b", "a\tb"]) {
    expect(validFileName(bad).ok).toBe(false);
  }
  expect(uploadFailed("a[1].png", VIDEO_TOO_LARGE)).toBe("![upload failed: a 1 .png: videos must be 64 mb or smaller.]()\n");
});
