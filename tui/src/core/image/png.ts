import { deflateSync } from "node:zlib";
import type { Raster } from "./raster";

const SIGNATURE = new Uint8Array([137, 80, 78, 71, 13, 10, 26, 10]);

const TABLE = ((): Uint32Array => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) {
      c = (c & 1) !== 0 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    }
    t[n] = c >>> 0;
  }
  return t;
})();

function crc(bytes: Uint8Array): number {
  let c = 0xffffffff;
  for (const b of bytes) {
    c = (TABLE[(c ^ b) & 0xff] ?? 0) ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) >>> 0;
}

function chunk(kind: string, body: Uint8Array): Uint8Array {
  const out = new Uint8Array(body.length + 12);
  const view = new DataView(out.buffer);
  view.setUint32(0, body.length);
  for (let i = 0; i < 4; i++) {
    out[4 + i] = kind.charCodeAt(i);
  }
  out.set(body, 8);
  view.setUint32(8 + body.length, crc(out.subarray(4, 8 + body.length)));
  return out;
}

export function encodePng(image: Raster, level = 6): Uint8Array {
  const header = new Uint8Array(13);
  const hv = new DataView(header.buffer);
  hv.setUint32(0, image.width);
  hv.setUint32(4, image.height);
  header.set([8, 6, 0, 0, 0], 8);
  const row = image.width * 4;
  const raw = new Uint8Array((row + 1) * image.height);
  for (let y = 0; y < image.height; y++) {
    raw[y * (row + 1)] = 0;
    raw.set(image.data.subarray(y * row, (y + 1) * row), y * (row + 1) + 1);
  }
  const parts = [SIGNATURE, chunk("IHDR", header), chunk("IDAT", new Uint8Array(deflateSync(raw, { level }))), chunk("IEND", new Uint8Array(0))];
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) {
    out.set(p, at);
    at += p.length;
  }
  return out;
}

export function guessExtension(bytes: Uint8Array): string | null {
  const starts = (sig: number[], from = 0): boolean => sig.every((b, i) => bytes[from + i] === b);
  if (starts([0x89, 0x50, 0x4e, 0x47])) {
    return "png";
  }
  if (starts([0xff, 0xd8, 0xff])) {
    return "jpg";
  }
  if (starts([0x47, 0x49, 0x46, 0x38])) {
    return "gif";
  }
  if (starts([0x52, 0x49, 0x46, 0x46]) && starts([0x57, 0x45, 0x42, 0x50], 8)) {
    return "webp";
  }
  return null;
}
