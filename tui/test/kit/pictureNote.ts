import { encodePng } from "../../src/core/image/png";
import { raster } from "../../src/core/image/raster";
import { BlobDir, Store } from "../../src/store/repo";
import type { TempData } from "./tempData";
import { join } from "node:path";

export const PICTURE_TITLE = "pictures";

export function dataWithPicture(data: TempData): void {
  const img = raster(64, 32);
  for (let y = 0; y < 32; y++) {
    for (let x = 0; x < 64; x++) {
      const at = (y * 64 + x) * 4;
      img.data[at] = 255 - x * 4;
      img.data[at + 1] = y * 8;
      img.data[at + 2] = x * 4;
      img.data[at + 3] = 255;
    }
  }
  const png = encodePng(img, 9);
  const opened = Store.open(data.dbPath());
  if (!opened.ok) {
    throw new Error("the store opens");
  }
  const id = opened.data.createFileFromBytes(new BlobDir(join(data.path, "blobs")), "picture.png", "image/png", png);
  if (!id.ok) {
    throw new Error("a cached file");
  }
  const made = opened.data.createNote({ title: PICTURE_TITLE, content: `before\n\n![picture.png|320](/api/files/${id.data}/content)\n\nafter\n` });
  if (!made.ok) {
    throw new Error("a note");
  }
  opened.data.close();
}
