import { expect, test } from "bun:test";
import { copyFileSync, mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { UNAVAILABLE } from "../../src/core/attachments";
import { REUSE_TITLE } from "../../src/app/attach/dialog";
import { ATTACH_DIALOG, ATTACH_VIEWER, NOTE } from "../../src/app/screens/ids";
import { viewerOpen } from "../../src/app/shell/pages";
import { originalRel } from "../../src/store/repo";
import { alt, chord, click, event, ex, key, newNote, paste, runCommand, text, typeText, vim } from "../kit/drive";
import { answerFiles, Harness, must } from "../kit/harness";
import { find } from "../kit/look";
import { append, field, fixture, fixtureBytes, flatShown, pictureRows, shown } from "../kit/files";

function reader(h: Harness): [number, string] {
  const v = h.app.attach.viewer;
  if (v === null) {
    throw new Error("the viewer is open");
  }
  const info = h.app.attach.info.get(v.src);
  if (info === undefined || !info.ok || info.data.t !== "pdf") {
    throw new Error("the pdf was read");
  }
  const page = info.data.pdf.pages[v.page - 1] ?? "";
  return [v.page, page.split("\n")[v.line] ?? ""];
}

test("imports cached originals, navigates pdf pages, reuses and renames stable attachments", async () => {
  const h = Harness.withNotes(120, 60);
  newNote(h);
  typeText(h, "Attachment test\n\n");
  ex(h, "attach");
  expect(h.app.focus).toBe(ATTACH_DIALOG);
  expect(await shown(h)).toContain("attach files");
  typeText(h, fixture("png"));
  key(h, "enter");
  expect(h.app.focus).toBe(NOTE);
  paste(h, fixture("pdf"));
  await answerFiles(h);
  const t = text(h);
  expect(t).toContain("\n![attachment.png](/api/files/");
  expect(t).toContain("\n![\u{1f4c4} attachment.pdf](/api/files/");
  expect(t).not.toContain("test/fixtures");
  expect(await pictureRows(h)).toBeGreaterThan(10);
  const image = h.app.attach.files.find((f) => f.name === "attachment.png");
  expect(image).toBeDefined();
  if (image === undefined) {
    return;
  }
  expect(h.app.attach.info.get(`file:${image.id}`)).toEqual({ ok: true, data: { t: "image", width: 1200, height: 800 } });
  expect(image.cached).toBe(true);
  expect(h.syncSent).toEqual([]);
  key(h, "up");
  expect(await shown(h)).toContain("page 1 of 2");
  chord(h, "pageDown", { alt: true });
  expect(await shown(h)).toContain("attachment.pdf \u00b7 page 2 of 2");
  expect([...h.app.attach.pictures.keys()].some((k) => k.split("|")[7] === "2")).toBe(true);
  chord(h, "pageDown", { alt: true });
  expect(await shown(h)).toContain("page 2 of 2");
  alt(h, "o");
  expect(viewerOpen(h.app)).toBe(true);
  expect(h.app.focus).toBe(ATTACH_VIEWER);
  expect(h.app.attach.viewer?.kind).toBe("pdf");
  const s1 = await shown(h);
  expect(s1.includes("attachment.pdf") && s1.includes("page 2 / 2 \u00b7 fit width")).toBe(true);
  key(h, "/");
  typeText(h, "aurora-on-page-1");
  expect(reader(h)[0]).toBe(1);
  const s2 = await shown(h);
  expect(s2).toContain("search pdf: aurora-on-page-1");
  expect(s2).toContain("1 of 1 pages");
  key(h, "esc");
  expect(h.app.focus).toBe(ATTACH_VIEWER);
  key(h, "t");
  const s3 = await shown(h);
  expect(s3.includes("outline") && s3.includes("p. 1") && s3.includes("p. 2")).toBe(true);
  key(h, "down");
  key(h, "enter");
  expect(reader(h)[0]).toBe(2);
  chord(h, "T", { shift: true });
  expect(await shown(h)).toContain("page 2 / 2 \u00b7 text");
  while (!reader(h)[1].includes("aurora-on-page-2")) {
    const before = reader(h)[1];
    key(h, "down");
    expect(reader(h)[1]).not.toBe(before);
  }
  key(h, "v");
  expect(await shown(h)).toContain("1 line selected");
  expect(await shown(h)).toContain("VISUAL");
  chord(h, "Y", { shift: true });
  const quote = h.copied[h.copied.length - 1] ?? "";
  expect(quote).toContain("#page=2");
  expect(quote).toContain("> Search token: aurora-on-page-2.");
  expect(quote).toContain("selection=");
  const link = quote.split("\n").pop() ?? "";
  key(h, "esc");
  key(h, "esc");
  expect(viewerOpen(h.app)).toBe(true);
  key(h, "esc");
  expect(viewerOpen(h.app)).toBe(false);
  expect(h.app.focus).toBe(NOTE);
  chord(h, "end", { ctrl: true });
  ex(h, "reuse");
  const s4 = await shown(h);
  expect(s4.includes(REUSE_TITLE) && s4.includes("attachment.pdf")).toBe(true);
  typeText(h, "png");
  expect(await shown(h)).not.toContain("attachment.pdf  ");
  key(h, "enter");
  expect(text(h).split("![attachment.png](").length - 1).toBe(2);
  expect(h.app.attach.files.length).toBe(2);
  append(h);
  typeText(h, "\n\n");
  paste(h, link);
  typeText(h, "\n");
  vim(h, "<Esc>");
  runCommand(h, "note.mode_reading");
  expect(h.app.note?.editor.mode()).toBe("reading");
  await answerFiles(h);
  const at = find(h, "attachment.pdf, page 2");
  expect(at).not.toBeNull();
  if (at === null) {
    return;
  }
  click(h, at[0], at[1]);
  expect(viewerOpen(h.app)).toBe(true);
  await answerFiles(h);
  const v = h.app.attach.viewer;
  expect(v?.page).toBe(2);
  expect(v?.anchor).not.toBeNull();
  expect(reader(h)[1]).toContain("aurora-on-page-2");
  expect(await shown(h)).toContain("page 2 / 2 \u00b7 1 line selected");
  key(h, "q");
  key(h, "q");
  key(h, "q");
  expect(viewerOpen(h.app)).toBe(false);
  expect(h.filesSent.some((r) => r.t === "attach")).toBe(true);
  expect(h.syncSent).toEqual([]);
  expect(h.opened).toEqual([]);
});

test("a path prompt completes with tab and says what it could not import", async () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  mkdirSync(join(h.dir, "pictures"));
  copyFileSync(fixture("png"), join(h.dir, "pictures/cat.png"));
  writeFileSync(join(h.dir, "pictures/notes.txt"), "text");
  alt(h, "a");
  expect(field(h)).toBe("~/");
  typeText(h, "pic");
  key(h, "tab");
  expect(field(h)).toBe("~/pictures/");
  key(h, "tab");
  const s = await shown(h);
  expect(s.includes("cat.png") && s.includes("notes.txt")).toBe(true);
  typeText(h, "c");
  key(h, "tab");
  expect(field(h)).toBe("~/pictures/cat.png");
  key(h, "enter");
  expect(text(h)).toContain("![cat.png](");
  alt(h, "a");
  expect(field(h)).toBe("~/pictures/");
  typeText(h, "notes.txt");
  key(h, "enter");
  expect(await flatShown(h)).toContain("could not import: notes.txt");
  expect(h.app.attach.files.length).toBe(1);
  alt(h, "a");
  key(h, "esc");
  expect(h.app.attach.dialog).toBeNull();
  expect(h.app.focus).toBe(NOTE);
});

test("a pasted path that is no file is pasted as text and reading view attaches nothing", () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  paste(h, "/no/such/place/cat.png");
  expect(text(h)).toBe("/no/such/place/cat.png");
  expect(h.app.attach.files).toEqual([]);
  runCommand(h, "note.mode_reading");
  h.app.runCommand("note.attach");
  expect(h.app.attach.dialog).toBeNull();
});

test("an attachment that is not on this device says so and retries with a sync", async () => {
  const h = Harness.withNotes(120, 40);
  const id = must(h.store.createFileFromBytes(h.blobs, "far.png", "image/png", new TextEncoder().encode("x")));
  must(h.blobs.remove(originalRel(id, "png")));
  newNote(h);
  paste(h, `![far.png](/api/files/${id}/content)\n\nafter`);
  expect(await shown(h)).toContain(UNAVAILABLE);
  key(h, "up");
  key(h, "up");
  alt(h, "o");
  const s = await shown(h);
  expect(s.includes(UNAVAILABLE) && s.includes("r retries")).toBe(true);
  key(h, "r");
  expect(h.syncSent[h.syncSent.length - 1]).toEqual({ t: "run" });
  must(h.blobs.write(originalRel(id, "png"), fixtureBytes("png")));
  event(h, { t: "sync", event: { t: "finished" } });
  const s2 = await shown(h);
  expect(s2.includes("far.png") && s2.includes("1200\u00d7800 \u00b7 fit")).toBe(true);
  key(h, "esc");
  expect(await pictureRows(h)).toBeGreaterThan(5);
});
