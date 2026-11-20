import { expect, test } from "bun:test";
import { embedsIn, type Embed } from "../../src/core/attachments";
import { MAX_ROWS, PDF_ROWS, resized, Sizer, wrapped } from "../../src/app/attach/embed";
import { emptyPdf, type Answer, type Info } from "../../src/app/attach/graphics";
import { fileLinks } from "../../src/app/attach/caret";
import { firstMatch, KEY_ZOOM, lineAt, selectedText, WHEEL_ZOOM } from "../../src/app/attach/viewer";

const ID = "3f2b8c1e-5a4d-4e6f-9a7b-1c2d3e4f5a6b";

function line(alt: string, title: string): string {
  return `![${alt}](http://127.0.0.1:1/api/files/${ID}/content${title})`;
}

function sizer(known: Answer<Info>): Sizer {
  const s = new Sizer("halfblocks", [8, 16]);
  s.learn(`file:${ID}`, known);
  return s;
}

function first(text: string): Embed {
  const e = embedsIn(text)[0];
  if (e === undefined) {
    throw new Error("no embed");
  }
  return e;
}

test("a picture takes the rows of its shape at the width of the text", () => {
  const s = sizer({ ok: true, data: { t: "image", width: 400, height: 300 } });
  expect(s.rows(line("cat", ""), 80)).toBe(MAX_ROWS);
  expect(s.rows(line("cat", ""), 40)).toBe(15);
  expect(s.block(first(line("cat|160", "")), 80)).toEqual({ cols: 20, rows: 8, picture: 8 });
  expect(s.block(first(line("cat|4000", "")), 40).cols).toBe(40);
  expect(s.rows(line("cat|160x64", ""), 80)).toBe(4);
});

test("a line without an embed or with an unknown picture keeps no rows", () => {
  const unknown = new Sizer("halfblocks", [8, 16]);
  expect(unknown.rows(line("cat", ""), 80)).toBe(0);
  expect(unknown.rows("plain text", 80)).toBe(0);
  expect(unknown.rows(line("\u{1f4c4} a.pdf", ' "open:x"'), 80)).toBe(1);
  expect(unknown.rows(line("clip.mp4", ' "video"'), 80)).toBe(1);
});

test("a pdf, a video and a failure have their rows", () => {
  const pdf = sizer({ ok: true, data: { t: "pdf", pdf: emptyPdf() } });
  const pictured = sizer({ ok: true, data: { t: "pdf", pdf: { ...emptyPdf(), sizes: [[300, 400]] } } });
  const embed = first(line("\u{1f4c4} a.pdf", ' "open:x"'));
  expect(pictured.block(embed, 80)).toEqual({ cols: 40, rows: MAX_ROWS, picture: MAX_ROWS });
  expect(pictured.setCap(12)).toBe(true);
  expect(pictured.block(embed, 80)).toEqual({ cols: 40, rows: 12, picture: 12 });
  expect(pictured.block(embed, 20)).toEqual({ cols: 10, rows: 7, picture: 7 });
  expect(pdf.rows(line("\u{1f4c4} a.pdf", ' "open:x"'), 80)).toBe(PDF_ROWS);
  expect(pdf.rows(line("\u{1f4c4} a.pdf|600x400", ' "open:x"'), 80)).toBe(MAX_ROWS);
  expect(pdf.rows(line("\u{1f4c4} a.pdf|600x96", ' "open:x"'), 80)).toBe(6);
  const video = sizer({ ok: true, data: { t: "video", thumbnail: [320, 160] } });
  expect(video.block(first(line("clip.mp4|160", ' "video"')), 80)).toEqual({ cols: 20, rows: 6, picture: 5 });
  expect(sizer({ ok: true, data: { t: "video", thumbnail: null } }).rows(line("clip.mp4", ' "video"'), 80)).toBe(1);
  const failed = sizer({ ok: false, error: "attachment unavailable. retry when connected." });
  expect(failed.rows(line("cat", ""), 80)).toBe(1);
  failed.forgetFailures();
  expect(failed.rows(line("cat", ""), 80)).toBe(0);
});

test("images switched off keep no rows", () => {
  const s = sizer({ ok: true, data: { t: "image", width: 400, height: 300 } });
  s.setGraphics("off", [8, 16]);
  expect(s.rows(line("cat", ""), 80)).toBe(0);
});

test("a resize steps by a tenth of the text and stays inside it", () => {
  const e = (alt: string): Embed => first(line(alt, ""));
  expect(resized(e("cat"), false, 704, 8)).toEqual([640, null]);
  expect(resized(e("cat|640"), false, 704, 8)).toEqual([576, null]);
  expect(resized(e("cat|640"), true, 704, 8)).toEqual([704, null]);
  expect(resized(e("cat|704"), true, 704, 8)).toBeNull();
  expect(resized(e("cat"), true, 704, 8)).toBeNull();
  expect(resized(e("cat|96"), false, 704, 8)).toEqual([80, null]);
  expect(resized(e("cat|80"), false, 704, 8)).toBeNull();
  expect(resized(e("\u{1f4c4} a.pdf|640x400"), false, 704, 8)).toEqual([576, 400]);
});

test("text wraps at blanks and keeps its lines", () => {
  expect(wrapped("one two three\n\nfour", 8)).toEqual([[0, "one two"], [0, "three"], [1, ""], [2, "four"]]);
  expect(wrapped("abcdefghij", 4)).toEqual([[0, "abcd"], [0, "efgh"], [0, "ij"]]);
  expect(wrapped("", 4)).toEqual([[0, ""]]);
});

test("links to attachments are found and embeds are not links", () => {
  const url = `http://127.0.0.1:1/api/files/${ID}/content`;
  expect(fileLinks(`see [report, p. 2](${url}#page=2) and ![cat](${url}) or [web](https://example.com)`)).toEqual([[`${url}#page=2`, "report, p. 2"]]);
  expect(fileLinks("plain text ]( not closed")).toEqual([]);
  expect(fileLinks(`[[file:${ID}#page=2&selection=3%2C9|a.pdf, page 2]] ![[file:${ID}|a.pdf]]`)).toEqual([[`file:${ID}#page=2&selection=3%2C9`, "a.pdf, page 2"]]);
  expect(fileLinks("[[a note]] [[file:]]")).toEqual([]);
  expect(fileLinks(`![\u{1f4c4} a.pdf](${url} "open:${url}")`)).toEqual([]);
});

const PAGE = "Title \u2014 \u00e9\n\nSearch token: aurora-on-page-2.\nlast";

test("a selection is whole lines with javascript offsets", () => {
  const [text, from, to] = selectedText(PAGE, 2, 2);
  expect(text).toBe("Search token: aurora-on-page-2.");
  expect([from, to]).toEqual([11, 42]);
  expect(lineAt(PAGE, from)).toBe(2);
  expect(lineAt(PAGE, to - 1)).toBe(2);
  const [both, f2, t2] = selectedText(PAGE, 2, 3);
  expect(both).toBe("Search token: aurora-on-page-2.\nlast");
  expect([lineAt(PAGE, f2), lineAt(PAGE, t2 - 1)]).toEqual([2, 3]);
  expect(lineAt(PAGE, 0)).toBe(0);
  expect(lineAt(PAGE, 9999)).toBe(3);
});

test("the wheel and the key zoom as the lightbox does", () => {
  expect(WHEEL_ZOOM.toFixed(4)).toBe("1.1052");
  expect((WHEEL_ZOOM * KEY_ZOOM).toFixed(4)).toBe("1.3815");
});

test("the first line holding the text is found whatever its case", () => {
  expect(firstMatch(PAGE, "AURORA")).toBe(2);
  expect(firstMatch(PAGE, "nowhere")).toBeNull();
});
