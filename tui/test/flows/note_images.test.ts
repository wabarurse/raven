import { expect, test } from "bun:test";
import { embedsIn, type Embed } from "../../src/core/attachments";
import { encodePng } from "../../src/core/image/png";
import { raster } from "../../src/core/image/raster";
import { applyDisplay } from "../../src/app/attach/actions";
import { INLINE_MAX_ROWS, PDF_PICTURE_HINT } from "../../src/app/attach/embed";
import { IMAGE_COPIED } from "../../src/app/attach/flow";
import { IMAGES_OFF } from "../../src/app/attach/viewer";
import { NOTE } from "../../src/app/screens/ids";
import { viewerOpen } from "../../src/app/shell/pages";
import { defaultSettings } from "../../src/store/settings";
import { advance, alt, chord, click, event, key, mouse, newNote, open, paste, stored, text, typeText, vim } from "../kit/drive";
import { answerFiles, Harness, must } from "../kit/harness";
import { textArea } from "../kit/look";
import { coloured, fixture, flatShown, shown } from "../kit/files";

const TOKEN = "wab192";
const GREEN: [number, number, number, number] = [74, 222, 128, 255];
const GREEN_RGB: [number, number, number] = [74, 222, 128];

function greenPng(): Uint8Array {
  return encodePng(raster(400, 300, GREEN), 9);
}

function dataUri(png: Uint8Array): string {
  return `data:image/png;base64,${Buffer.from(png).toString("base64")}`;
}

async function pictureWidth(h: Harness): Promise<number> {
  return Math.max(0, ...(await coloured(h, GREEN_RGB)).map(([, , cells]) => cells));
}

async function greenRows(h: Harness): Promise<number> {
  return (await coloured(h, GREEN_RGB)).length;
}

async function onThePicture(h: Harness): Promise<[number, number]> {
  const rows = await coloured(h, GREEN_RGB);
  const [row, first, cells] = rows[Math.floor(rows.length / 2)] ?? [0, 0, 0];
  return [first + Math.floor(cells / 2), row];
}

function zoom(h: Harness): string {
  return (h.app.attach.viewer?.zoom ?? 0).toFixed(4);
}

function embedOf(line: string): Embed {
  const e = embedsIn(line)[0];
  if (e === undefined) {
    throw new Error("an embed");
  }
  return e;
}

test("an attached image is text width, resizes into the markdown, survives the cursor and reopening and previews on click", async () => {
  const h = Harness.withNotes(120, 60);
  applyDisplay(h.app, { ...defaultSettings().display, inlineMaxRows: 200 });
  newNote(h);
  typeText(h, `${TOKEN} intro`);
  paste(h, `\n\n![cat](${dataUri(greenPng())})\n\nafter`);
  await answerFiles(h);
  const textWidth = textArea(h).width;
  expect(textWidth).toBeGreaterThan(40);
  expect(await pictureWidth(h)).toBe(textWidth);
  expect(await greenRows(h)).toBe(Math.ceil((textWidth * 8 * 300) / (400 * 16)));
  const s = await shown(h);
  expect(s.includes("\u{f1c5} cat") && !s.includes("![cat")).toBe(true);
  expect(s).toContain("after");
  const [column, row] = await onThePicture(h);
  click(h, column, row);
  expect(viewerOpen(h.app)).toBe(true);
  expect(h.app.attach.viewer?.kind).toBe("image");
  const s2 = await shown(h);
  expect(s2.includes("400\u00d7300 \u00b7 fit") && !s2.includes("![cat")).toBe(true);
  expect(await greenRows(h)).toBeGreaterThan(30);
  const fit = Number.parseFloat(zoom(h));
  event(h, { t: "mouse", mouse: { kind: { t: "scrollUp" }, column, row, shift: false, alt: false, ctrl: true } });
  expect(zoom(h)).toBe((fit * 1.1051709180756477).toFixed(4));
  key(h, "+");
  expect(zoom(h)).toBe((fit * 1.1051709180756477 * 1.25).toFixed(4));
  expect(await shown(h)).toContain(`${String(Math.round(fit * 1.1051709180756477 * 1.25 * 100))}%`);
  key(h, "0");
  expect(await shown(h)).toContain("400\u00d7300 \u00b7 fit");
  key(h, "q");
  expect(viewerOpen(h.app)).toBe(false);
  expect(h.app.focus).toBe(NOTE);
  expect(await pictureWidth(h)).toBe(textWidth);
  key(h, "up");
  key(h, "up");
  alt(h, "-");
  const expected = textWidth * 8 - 64;
  expect(text(h)).toContain(`![cat|${String(expected)}](`);
  expect(await pictureWidth(h)).toBe(expected / 8);
  advance(h, 800);
  const kept = stored(h, "new note (1)") ?? "";
  expect(kept.includes(TOKEN) && kept.includes(`![cat|${String(expected)}](`)).toBe(true);
  expect(await shown(h)).toContain(`![cat|${String(expected)}]`);
  expect(await pictureWidth(h)).toBe(expected / 8);
  chord(h, "end", { ctrl: true });
  expect(await shown(h)).not.toContain("![cat");
  expect(await pictureWidth(h)).toBe(expected / 8);
  newNote(h);
  expect(await greenRows(h)).toBe(0);
  open(h, "new note (1)");
  expect(await pictureWidth(h)).toBe(expected / 8);
  expect(text(h)).toContain(`![cat|${String(expected)}](`);
  chord(h, "home", { ctrl: true });
  key(h, "down");
  key(h, "down");
  alt(h, "+");
  expect(text(h)).toContain(`![cat|${String(textWidth * 8)}](`);
  const before = text(h);
  alt(h, "+");
  expect(text(h)).toBe(before);
});

test("a pdf embed gets the same treatment: text width, wxh persisted, preview", async () => {
  const h = Harness.withNotes(120, 60);
  newNote(h);
  typeText(h, `${TOKEN} pdf\n\n`);
  paste(h, fixture("pdf"));
  await answerFiles(h);
  const t = text(h);
  const id = h.app.attach.files[0]?.id ?? "";
  expect(t).toContain(`![\u{1f4c4} attachment.pdf](/api/files/${id}/content "open:/api/files/${id}/content")`);
  key(h, "up");
  await answerFiles(h);
  const textWidth = textArea(h).width;
  const line = t.split("\n").find((l) => l.includes("![\u{1f4c4}")) ?? "";
  const block = h.app.attach.sizer.block(embedOf(line), textWidth);
  expect(block.cols).toBe(Math.floor(textWidth / 2));
  expect(block.picture === block.rows && block.rows <= INLINE_MAX_ROWS).toBe(true);
  chord(h, "end", { ctrl: true });
  const s = await shown(h);
  expect(s.includes("\u{f1c1} attachment.pdf") && s.includes("attachment.pdf \u00b7 page 1 of 2")).toBe(true);
  expect(s).toContain(PDF_PICTURE_HINT);
  expect([...h.app.attach.pictures.keys()].some((k) => k.split("|")[7] === "1")).toBe(true);
  vim(h, "<Esc>ggdGi");
  paste(h, `${TOKEN} pdf\n\n![\u{1f4c4} report.pdf|600x96](/api/files/${id}/content "open:/api/files/${id}/content")\n`);
  const sizedLine = text(h).split("\n").find((l) => l.includes("![\u{1f4c4}")) ?? "";
  const sized = h.app.attach.sizer.block(embedOf(sizedLine), textWidth);
  expect([sized.cols, sized.rows]).toEqual([75, 6]);
  key(h, "up");
  alt(h, "-");
  expect(text(h)).toContain("![\u{1f4c4} report.pdf|536x96](");
  advance(h, 800);
  expect(stored(h, "new note (1)") ?? "").toContain("![\u{1f4c4} report.pdf|536x96](");
  alt(h, "o");
  expect(viewerOpen(h.app)).toBe(true);
  expect(h.app.attach.viewer?.kind).toBe("pdf");
  const s2 = await shown(h);
  expect(s2.includes("attachment.pdf") && s2.includes("page 1 / 2") && !s2.includes("![\u{1f4c4}")).toBe(true);
  const info = [...h.app.attach.info.values()][0];
  expect(info !== undefined && info.ok && info.data.t === "pdf" && info.data.pdf.pages.length === 2).toBe(true);
  key(h, "esc");
  expect(viewerOpen(h.app)).toBe(false);
});

async function copyImage(cached: boolean): Promise<void> {
  const h = Harness.withNotes(120, 60);
  const png = greenPng();
  const src = cached ? `/api/files/${must(h.store.createFileFromBytes(h.blobs, "copy-image.png", "image/png", png))}/content` : dataUri(png);
  newNote(h);
  paste(h, `${TOKEN} copy ${cached ? "cached" : "data"}\n\n![green|120](${src})\n\nafter`);
  expect(await pictureWidth(h)).toBe(15);
  const before = text(h);
  const copied = h.pictureClipboard.set;
  for (const preview of [false, true]) {
    if (preview) {
      const [c, r] = await onThePicture(h);
      click(h, c, r);
      expect(viewerOpen(h.app)).toBe(true);
    }
    const [column, row] = await onThePicture(h);
    const had = copied.length;
    mouse(h, { t: "down", button: "right" }, column, row);
    expect(copied.length).toBe(had + 1);
    const last = copied[copied.length - 1];
    expect([last?.width, last?.height]).toEqual([400, 300]);
    const data = last?.data ?? new Uint8Array();
    expect(data.length).toBe(400 * 300 * 4);
    expect([...data.subarray(0, 4)]).toEqual(GREEN);
    expect([...data.subarray(data.length - 4)]).toEqual(GREEN);
    expect(await flatShown(h)).toContain(IMAGE_COPIED);
    expect(text(h)).toBe(before);
    if (preview) {
      key(h, "c");
      expect(copied.length).toBe(had + 2);
      key(h, "esc");
    }
    expect(viewerOpen(h.app)).toBe(false);
  }
  key(h, "up");
  key(h, "up");
  alt(h, "c");
  expect(copied.length).toBe(4);
  expect(h.filesSent.some((r) => r.t === "copyImage")).toBe(true);
  advance(h, 800);
  expect(stored(h, "new note (1)")).toBe(before);
}

test("copy image copies full image pixels from a data note embed and its preview", () => copyImage(false));
test("copy image copies full image pixels from a cached note embed and its preview", () => copyImage(true));

test("the image on the clipboard is pasted as an attachment", async () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  alt(h, "v");
  expect(await flatShown(h)).toContain("there is no image on the clipboard");
  expect(h.app.attach.files).toEqual([]);
  h.pictureClipboard.image = raster(64, 32, GREEN);
  alt(h, "v");
  expect(text(h)).toContain("![image.png](/api/files/");
  expect(h.app.attach.files.length).toBe(1);
  expect(h.app.attach.files[0]?.mimeType).toBe("image/png");
  expect(await greenRows(h)).toBeGreaterThan(0);
  expect([...h.app.attach.info.values()][0]).toEqual({ ok: true, data: { t: "image", width: 64, height: 32 } });
});

test("images switched off leave a card with the picture size", async () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  paste(h, `intro\n\n![cat](${dataUri(greenPng())})\n\nafter`);
  expect(await greenRows(h)).toBeGreaterThan(0);
  h.carryOut(h.app.runCommand("images.cycle"));
  expect(await greenRows(h)).toBe(0);
  expect(await shown(h)).toContain("\u{f1c5} cat \u00b7 400\u00d7300");
  expect(h.settings[h.settings.length - 1]).toEqual(["twozero.tui.images", "off"]);
  key(h, "up");
  key(h, "up");
  alt(h, "o");
  expect(await shown(h)).toContain(IMAGES_OFF);
  key(h, "esc");
  advance(h, 800);
  const again = h.relaunch();
  open(again, "new note (1)");
  expect(await greenRows(again)).toBe(0);
  expect(await shown(again)).toContain("\u{f1c5} cat \u00b7 400\u00d7300");
});
