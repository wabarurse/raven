import { readFileSync } from "node:fs";
import { join } from "node:path";
import { encodePng } from "../../src/core/image/png";
import { raster } from "../../src/core/image/raster";
import { newNote, paste } from "./drive";
import { must, runFiles, type Harness } from "./harness";

export function quarters(): Uint8Array {
  const image = raster(16, 8);
  for (let y = 0; y < 8; y++) {
    for (let x = 0; x < 16; x++) {
      const c = x < 8 ? (y < 4 ? [220, 40, 40] : [40, 80, 220]) : y < 4 ? [40, 180, 80] : [230, 200, 40];
      image.data.set([c[0] ?? 0, c[1] ?? 0, c[2] ?? 0, 255], (y * 16 + x) * 4);
    }
  }
  return encodePng(image);
}

export function reportPdf(): Uint8Array {
  return new Uint8Array(readFileSync(join(import.meta.dir, "../../../desktop/e2e/fixtures/attachment.pdf")));
}

export async function withAttachments(h: Harness): Promise<void> {
  const picture = must(h.store.createFileFromBytes(h.blobs, "quarters.png", "image/png", quarters()));
  const report = must(h.store.createFileFromBytes(h.blobs, "report.pdf", "application/pdf", reportPdf()));
  newNote(h);
  paste(h, `A picture, then a report.\n\n![quarters.png|160](/api/files/${picture}/content)\n\n![\u{1f4c4} report.pdf|600x80](/api/files/${report}/content "open:/api/files/${report}/content")\n\nafter`);
  h.carryOut([{ t: "files", request: { t: "list" } }]);
  await runFiles(h);
}

