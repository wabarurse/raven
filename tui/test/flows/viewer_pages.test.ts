import { expect, test } from "bun:test";
import { existsSync } from "node:fs";
import { join } from "node:path";
import { embedsIn } from "../../src/core/attachments";
import { encodePng } from "../../src/core/image/png";
import { raster } from "../../src/core/image/raster";
import { applyDisplay, setImages } from "../../src/app/attach/actions";
import { INLINE_MAX_ROWS } from "../../src/app/attach/embed";
import { enterLine, quickLookLine } from "../../src/app/attach/flow";
import { ZOOM_ONE, type PictureKey } from "../../src/app/attach/graphics";
import { closeQuickLook } from "../../src/app/attach/quick";
import { SELECT_FIRST } from "../../src/app/attach/viewer";
import { viewerOpen } from "../../src/app/shell/pages";
import { pdf } from "../../src/pages/fixture";
import { defaultSettings } from "../../src/store/settings";
import { alt, chord, click, ctrl, event, key, newNote, paste, text } from "../kit/drive";
import { answerFiles, Harness, must, runFiles } from "../kit/harness";
import { textArea } from "../kit/look";
import { flatShown, shown } from "../kit/files";

async function withPdf(h: Harness, pages: number): Promise<string> {
  const id = must(h.store.createFileFromBytes(h.blobs, "pages.pdf", "application/pdf", pdf(pages)));
  const picture = must(h.store.createFileFromBytes(h.blobs, "green.png", "image/png", encodePng(raster(400, 300, [74, 222, 128, 255]))));
  newNote(h);
  paste(h, `intro\n\n![\u{1f4c4} pages.pdf](/api/files/${id}/content "open:/api/files/${id}/content")\n\n![green.png](/api/files/${picture}/content)\n\nend`);
  h.carryOut([{ t: "files", request: { t: "list" } }]);
  await runFiles(h);
  return id;
}

async function openPdf(h: Harness): Promise<void> {
  chord(h, "home", { ctrl: true });
  key(h, "down");
  key(h, "down");
  alt(h, "o");
  await answerFiles(h);
  expect(viewerOpen(h.app)).toBe(true);
  expect(h.app.attach.viewer?.kind).toBe("pdf");
}

const page = (h: Harness): number => h.app.attach.viewer?.page ?? 0;

function lastKey(h: Harness): PictureKey {
  for (let i = h.filesSent.length - 1; i >= 0; i--) {
    const r = h.filesSent[i];
    if (r !== undefined && r.t === "picture" && r.key.rows === 0) {
      return r.key;
    }
  }
  throw new Error("the viewer asked for a picture");
}

async function keys(h: Harness, typed: string): Promise<void> {
  for (const c of typed) {
    if (c === c.toUpperCase() && c !== c.toLowerCase()) {
      chord(h, c, { shift: true });
    } else {
      key(h, c);
    }
  }
  await answerFiles(h);
}

const rendered = (h: Harness, p: number, w: number): boolean => h.files.pictures.rendered.some(([a, b]) => a === p && b === w);

test("pdf pages turn, jump and zoom, re-rendering at the new width", async () => {
  const h = Harness.withNotes(120, 40);
  await withPdf(h, 5);
  await openPdf(h);
  const s = await shown(h);
  expect(s.includes("pages.pdf") && s.includes("page 1 / 5 \u00b7 fit width")).toBe(true);
  expect(s.includes("VIEW") && s.includes("]/[ page")).toBe(true);
  const first = lastKey(h);
  expect([first.page, first.zoom, first.cols]).toEqual([1, ZOOM_ONE, 120]);
  expect(rendered(h, 1, 960)).toBe(true);
  const turns: [string, number][] = [["]", 2], ["[", 1], ["3G", 3], ["12G", 5], ["gg", 1], ["G", 5], ["2[", 3]];
  for (const [typed, want] of turns) {
    await keys(h, typed);
    expect(page(h)).toBe(want);
  }
  expect(await shown(h)).toContain("page 3 / 5");
  await keys(h, "+");
  const zoomed = lastKey(h);
  expect([zoomed.page, zoomed.zoom]).toEqual([3, 12500]);
  expect(rendered(h, 3, 1200)).toBe(true);
  expect(await shown(h)).toContain("page 3 / 5 \u00b7 125%");
  await keys(h, "-");
  expect(h.app.attach.viewer?.zoom.toFixed(3)).toBe("1.000");
  await keys(h, "0");
  expect(lastKey(h).zoom).toBeLessThan(ZOOM_ONE);
  expect(await shown(h)).toContain("page 3 / 5 \u00b7 fit");
  expect(h.app.attach.viewer?.fit).toEqual({ t: "page" });
  await keys(h, "w");
  expect(h.app.attach.viewer?.fit).toEqual({ t: "width" });
});

test("j scrolls through a page and on to the next and k comes back to its end", async () => {
  const h = Harness.withNotes(120, 40);
  await withPdf(h, 3);
  await openPdf(h);
  const v0 = h.app.attach.viewer;
  expect((v0?.stripRows ?? 0) > (v0?.viewRows ?? 0)).toBe(true);
  let steps = 0;
  while (page(h) === 1) {
    const before = h.app.attach.viewer?.scroll ?? 0;
    await keys(h, "j");
    steps += 1;
    expect(steps).toBeLessThan(200);
    if (page(h) === 1) {
      expect(h.app.attach.viewer?.scroll ?? 0).toBeGreaterThan(before);
    }
  }
  expect(h.app.attach.viewer?.scroll).toBe(0);
  await keys(h, "k");
  expect(page(h)).toBe(1);
  const v = h.app.attach.viewer;
  expect(v?.scroll).toBe((v?.stripRows ?? 0) - (v?.viewRows ?? 0));
  ctrl(h, "u");
  await answerFiles(h);
  const w = h.app.attach.viewer;
  const rows = w?.viewRows ?? 0;
  expect(w?.scroll).toBe((w?.stripRows ?? 0) - rows - Math.floor(rows / 2));
});

test("the pages either side are drawn ahead so turning needs nothing new", async () => {
  const h = Harness.withNotes(120, 40);
  await withPdf(h, 3);
  await openPdf(h);
  await keys(h, "]");
  expect(page(h)).toBe(2);
  const ahead = await h.files.idle();
  expect(ahead.flatMap((e) => (e.t === "picture" && e.picture.ok ? [e.key.page] : []))).toEqual([3]);
  for (const e of ahead) {
    event(h, { t: "files", event: e });
  }
  const asked = h.filesSent.length;
  await keys(h, "]");
  expect(page(h)).toBe(3);
  expect(h.filesSent.slice(asked).filter((r) => r.t === "picture")).toEqual([]);
  expect(await shown(h)).toContain("page 3 / 3");
});

test("space opens quick look and space, esc or q close it before going back", async () => {
  const h = Harness.withNotes(120, 40);
  const id = await withPdf(h, 2);
  await openPdf(h);
  await keys(h, " ");
  expect(h.files.quickLooks.length).toBe(1);
  expect(h.files.quickLooks[0]?.[0]?.endsWith(`files/${id}/original.pdf`)).toBe(true);
  expect(h.app.attach.quickLookOpen).toBe(true);
  expect(await shown(h)).toContain("\u2423 close quick look");
  await keys(h, " ");
  expect(h.files.quickLooksClosed).toBe(1);
  expect(h.app.attach.quickLookOpen).toBe(false);
  await keys(h, " ");
  key(h, "esc");
  await answerFiles(h);
  expect(h.files.quickLooksClosed).toBe(2);
  expect(viewerOpen(h.app)).toBe(true);
  await keys(h, " ");
  await keys(h, "q");
  expect(h.files.quickLooksClosed).toBe(3);
  expect(viewerOpen(h.app)).toBe(true);
  await keys(h, " ");
  expect(h.app.attach.quickLookOpen).toBe(true);
  click(h, 1, 0);
  await answerFiles(h);
  expect(viewerOpen(h.app)).toBe(false);
  expect(h.files.quickLooksClosed).toBe(4);
});

test("enter on an attachment opens quick look on half blocks and the viewer on pixels", async () => {
  const h = Harness.withNotes(120, 40);
  await withPdf(h, 2);
  const line = text(h).split("\n").find((l) => l.includes("![\u{1f4c4}")) ?? "";
  expect(enterLine(h.app, "plain words")).toBeNull();
  const commands = enterLine(h.app, line) ?? [];
  if (process.platform === "darwin") {
    expect(commands.map((c) => (c.t === "files" ? c.request.t : c.t))).toEqual(["quickLook"]);
    h.carryOut(commands);
    await runFiles(h);
    expect(viewerOpen(h.app)).toBe(false);
    expect(h.files.quickLooks.length).toBe(1);
    h.carryOut(closeQuickLook(h.app));
  } else {
    h.carryOut(commands);
    expect(viewerOpen(h.app)).toBe(true);
    key(h, "esc");
  }
  setImages(h.app, { t: "force", graphics: "kitty" });
  h.carryOut(enterLine(h.app, line) ?? []);
  expect(viewerOpen(h.app)).toBe(true);
  key(h, "esc");
  applyDisplay(h.app, { ...defaultSettings().display, enterOnAttachment: "quicklook" });
  const ql = enterLine(h.app, line) ?? [];
  expect(ql.map((c) => (c.t === "files" ? c.request.t : c.t))).toEqual(["quickLook"]);
  h.carryOut(ql);
  h.carryOut(closeQuickLook(h.app));
  setImages(h.app, { t: "force", graphics: "halfblocks" });
  applyDisplay(h.app, { ...defaultSettings().display, enterOnAttachment: "viewer" });
  h.carryOut(enterLine(h.app, line) ?? []);
  expect(viewerOpen(h.app)).toBe(true);
  key(h, "esc");
  h.carryOut(quickLookLine(h.app, line) ?? []);
  expect(h.app.attach.quickLookOpen).toBe(true);
  h.carryOut(quickLookLine(h.app, "anything") ?? []);
  expect(h.app.attach.quickLookOpen).toBe(false);
});

test("yy copies the page link or the picture, F reveals, o opens", async () => {
  const h = Harness.withNotes(120, 40);
  const id = await withPdf(h, 2);
  await openPdf(h);
  await keys(h, "]yy");
  const link = h.copied[h.copied.length - 1] ?? "";
  expect(link.includes(id) && link.includes("#page=2")).toBe(true);
  await keys(h, "Y");
  expect(await shown(h)).toContain(SELECT_FIRST);
  await keys(h, "F");
  expect(h.files.revealed[h.files.revealed.length - 1]?.endsWith(`files/${id}/original.pdf`)).toBe(true);
  await keys(h, "o");
  expect(h.files.opened[h.files.opened.length - 1]?.endsWith(`files/${id}/original.pdf`)).toBe(true);
  key(h, "esc");
  chord(h, "end", { ctrl: true });
  key(h, "up");
  key(h, "up");
  alt(h, "o");
  await answerFiles(h);
  expect(h.app.attach.viewer?.kind).toBe("image");
  await keys(h, "yy");
  expect(h.filesSent.some((r) => r.t === "copyImage")).toBe(true);
  expect(await flatShown(h)).toContain("image copied");
  await keys(h, "w++");
  const before = h.app.attach.viewer?.centreX ?? 0;
  await keys(h, "l");
  expect(h.app.attach.viewer?.centreX ?? 0).toBeGreaterThan(before);
  await keys(h, "j");
  expect(h.app.attach.viewer?.scroll ?? 0).toBeGreaterThan(0);
});

test("inline max rows caps a picture in the note", async () => {
  const h = Harness.withNotes(120, 60);
  await withPdf(h, 2);
  await answerFiles(h);
  const width = textArea(h).width;
  const line = text(h).split("\n").find((l) => l.includes("green.png")) ?? "";
  const embed = embedsIn(line)[0];
  expect(embed).toBeDefined();
  if (embed === undefined) {
    return;
  }
  expect(h.app.attach.sizer.block(embed, width).rows).toBe(INLINE_MAX_ROWS);
  applyDisplay(h.app, { ...defaultSettings().display, inlineMaxRows: 6 });
  expect(h.app.attach.sizer.block(embed, width).rows).toBe(6);
});

test("a pdf no renderer can draw is its text layer", async () => {
  const h = Harness.withNotes(120, 40);
  h.files.pictures.useRenderers("none");
  await withPdf(h, 2);
  chord(h, "home", { ctrl: true });
  key(h, "down");
  key(h, "down");
  expect(await shown(h)).toContain("token-1");
  alt(h, "o");
  const s = await shown(h);
  expect(s.includes("page 1 / 2 \u00b7 text") && s.includes("page 1 token-1")).toBe(true);
  key(h, "esc");
  expect(viewerOpen(h.app)).toBe(false);
});

test.if(Bun.which("pdftoppm") !== null)("pdftoppm draws the pages where coregraphics is not and keeps them on disk", async () => {
  const h = Harness.withNotes(120, 40);
  h.files.pictures.useRenderers("pdftoppm");
  const id = await withPdf(h, 2);
  await openPdf(h);
  await keys(h, "]");
  expect(await shown(h)).toContain("page 2 / 2 \u00b7 fit width");
  expect(rendered(h, 2, 960)).toBe(true);
  expect(existsSync(join(h.dir, `blobs/files/${id}/pages/2-960.png`))).toBe(true);
});
