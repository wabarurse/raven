import { test } from "bun:test";
import { pdf } from "../../src/pages/fixture";
import { alt, chord, ex, key, newNote, paste, typeText } from "../kit/drive";
import { answerFiles, must, runFiles, type Harness } from "../kit/harness";
import { withAttachments } from "../kit/attachments";
import { snapshotAtBothSizesAsync } from "./snap";

async function withPages(h: Harness): Promise<void> {
  const report = must(h.store.createFileFromBytes(h.blobs, "pages.pdf", "application/pdf", pdf(3)));
  newNote(h);
  paste(h, `pages\n\n![\u{1f4c4} pages.pdf](/api/files/${report}/content "open:/api/files/${report}/content")\n\nend`);
  h.carryOut([{ t: "files", request: { t: "list" } }]);
  await runFiles(h);
}

test("a picture in half blocks in the editor", () => snapshotAtBothSizesAsync("attachments_halfblocks", [], withAttachments));

test("the reuse picker", () =>
  snapshotAtBothSizesAsync("attachments_picker", [], async (h) => {
    await withAttachments(h);
    ex(h, "reuse");
    typeText(h, "r");
  }));

test("the pdf reader with a selection", () =>
  snapshotAtBothSizesAsync("attachments_reader", [], async (h) => {
    await withAttachments(h);
    chord(h, "end", { ctrl: true });
    key(h, "up");
    key(h, "up");
    alt(h, "o");
    await answerFiles(h);
    key(h, "]");
    chord(h, "T", { shift: true });
    for (let i = 0; i < 8; i++) {
      key(h, "down");
    }
    key(h, "v");
    key(h, "down");
  }));

test("the viewer on a pdf page", async () => {
  await snapshotAtBothSizesAsync("viewer_pdf_page", [], async (h) => {
    await withPages(h);
    chord(h, "home", { ctrl: true });
    key(h, "down");
    key(h, "down");
    alt(h, "o");
    await answerFiles(h);
    key(h, "]");
  });
  await snapshotAtBothSizesAsync("viewer_pdf_whole_page", [], async (h) => {
    await withPages(h);
    chord(h, "home", { ctrl: true });
    key(h, "down");
    key(h, "down");
    alt(h, "o");
    await answerFiles(h);
    key(h, "0");
  });
});

test("the viewer on a picture", () =>
  snapshotAtBothSizesAsync("viewer_picture", [], async (h) => {
    await withAttachments(h);
    chord(h, "home", { ctrl: true });
    key(h, "down");
    key(h, "down");
    alt(h, "o");
  }));
