import { NativeImage, type OptimizedBuffer } from "@opentui/core";
import { encodePng } from "../core/image/png";
import { crop } from "../core/image/raster";
import type { Buffer as Grid } from "../view/buffer";
import type { Placement, PixelRows } from "../view/picture";

const KEPT = 64;

function tmuxWrap(escape: string): string {
  return `\x1bPtmux;${escape.split("\x1b").join("\x1b\x1b")}\x1b\\`;
}

export function iterm2Sequence(p: Placement): string {
  const rows = p.rows;
  const ch = Math.max(1, rows.cell[1]);
  const top = p.skip * ch;
  const height = Math.max(1, Math.min(p.area.height * ch, rows.image.height - top));
  const part = crop(rows.image, 0, Math.min(top, Math.max(0, rows.image.height - 1)), rows.image.width, height);
  const png = encodePng(part);
  const body = `\x1b]1337;File=inline=1;size=${String(png.length)};width=${String(p.area.width)};height=${String(p.area.height)};preserveAspectRatio=0;doNotMoveCursor=1:${Buffer.from(png).toString("base64")}\x07`;
  const escape = rows.tmux ? tmuxWrap(body) : body;
  return `\x1b7\x1b[${String(p.area.y + 1)};${String(p.area.x + 1)}H${escape}\x1b8`;
}

function underneath(buffer: Grid, p: Placement): string {
  let sig = "";
  for (let y = p.area.y; y < p.area.y + p.area.height; y++) {
    for (let x = p.area.x; x < p.area.x + p.area.width; x++) {
      const c = buffer.cell(x, y);
      sig += c === null ? "." : `${c.symbol}${String(c.fg)}/${String(c.bg)}/${String(c.modifier)}${c.skip ? "s" : ""}|`;
    }
  }
  return String(Bun.hash(sig));
}

export class PictureCache {
  private images = new Map<number, NativeImage>();
  private shown = "";

  image(rows: PixelRows): NativeImage | null {
    const held = this.images.get(rows.id);
    if (held !== undefined) {
      this.images.delete(rows.id);
      this.images.set(rows.id, held);
      return held;
    }
    try {
      const made = NativeImage.fromRgba(rows.image.data, rows.image.width, rows.image.height);
      this.images.set(rows.id, made);
      while (this.images.size > KEPT) {
        const oldest = this.images.keys().next();
        if (oldest.done === true) {
          break;
        }
        this.images.get(oldest.value)?.dispose();
        this.images.delete(oldest.value);
      }
      return made;
    } catch {
      return null;
    }
  }

  draw(buffer: OptimizedBuffer, pictures: Placement[]): void {
    for (const p of pictures) {
      if (p.rows.graphics === "iterm2") {
        continue;
      }
      const image = this.image(p.rows);
      if (image === null) {
        continue;
      }
      const ch = Math.max(1, p.rows.cell[1]);
      const top = Math.min(p.skip * ch, Math.max(0, image.height - 1));
      const height = Math.max(1, Math.min(p.area.height * ch, image.height - top));
      buffer.drawImage(image, p.area.x, p.area.y, p.area.width, p.area.height, p.area.width * Math.max(1, p.rows.cell[0]), p.area.height * ch, 0, top, image.width, height, p.rows.graphics);
    }
  }

  iterm2(pictures: Placement[], force: boolean, buffer: Grid): string {
    const wanted = pictures.filter((p) => p.rows.graphics === "iterm2");
    const key = wanted.map((p) => `${String(p.rows.id)}@${String(p.area.x)},${String(p.area.y)},${String(p.area.width)},${String(p.area.height)}+${String(p.skip)}:${underneath(buffer, p)}`).join(";");
    if (key === this.shown && !force) {
      return "";
    }
    this.shown = key;
    return wanted.map(iterm2Sequence).join("");
  }

  dispose(): void {
    for (const image of this.images.values()) {
      image.dispose();
    }
    this.images.clear();
  }
}
