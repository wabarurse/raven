import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { decode } from "../../core/image/decode";
import { encodePng } from "../../core/image/png";
import type { Raster } from "../../core/image/raster";
import { err, ok, type Result } from "../../result";

export type ClipboardPictures = { get(): Raster | null; set(image: Raster): Result<null, string> };

export const noPictures: ClipboardPictures = {
  get: () => null,
  set: () => err("copy image needs the system clipboard"),
};

function osascript(script: string): number {
  try {
    return Bun.spawnSync(["osascript", "-e", script], { stdin: "ignore", stdout: "ignore", stderr: "ignore" }).exitCode;
  } catch {
    return 1;
  }
}

export const systemPictures: ClipboardPictures = {
  get(): Raster | null {
    if (process.platform !== "darwin") {
      return null;
    }
    const dir = mkdtempSync(join(tmpdir(), "raven-clip-"));
    const path = join(dir, "clip.png");
    try {
      const script = `set f to open for access POSIX file "${path}" with write permission\ntry\nwrite (the clipboard as «class PNGf») to f\nend try\nclose access f`;
      if (osascript(script) !== 0) {
        return null;
      }
      const bytes = new Uint8Array(readFileSync(path));
      if (bytes.length === 0) {
        return null;
      }
      const image = decode(bytes);
      return image.ok ? image.data : null;
    } catch {
      return null;
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  },
  set(image: Raster): Result<null, string> {
    if (process.platform !== "darwin") {
      return err("the clipboard is not available");
    }
    const dir = mkdtempSync(join(tmpdir(), "raven-clip-"));
    const path = join(dir, "copy.png");
    try {
      writeFileSync(path, encodePng(image));
      const code = osascript(`set the clipboard to (read (POSIX file "${path}") as «class PNGf»)`);
      return code === 0 ? ok(null) : err("the clipboard is not available");
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  },
};
