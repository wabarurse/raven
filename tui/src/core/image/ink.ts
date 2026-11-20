import type { Raster } from "./raster";

export const INK_DISTANCE = 64;
const INK_SHARE = 60;

type Rgb = [number, number, number];

function distance(a: Rgb, b: Rgb): number {
  return Math.max(Math.abs(a[0] - b[0]), Math.abs(a[1] - b[1]), Math.abs(a[2] - b[2]));
}

function at(image: Raster, x: number, y: number): Rgb {
  const i = (y * image.width + x) * 4;
  return [image.data[i] ?? 0, image.data[i + 1] ?? 0, image.data[i + 2] ?? 0];
}

export function paper(image: Raster): Rgb {
  const { width: w, height: h } = image;
  if (w === 0 || h === 0) {
    return [255, 255, 255];
  }
  const step = Math.max(1, Math.ceil(Math.sqrt(Math.floor((w * h) / 250_000))));
  const counts = new Uint32Array(4096);
  const sums = new Float64Array(4096 * 3);
  for (let y = 0; y < h; y += step) {
    for (let x = 0; x < w; x += step) {
      const p = at(image, x, y);
      const b = ((p[0] >> 4) << 8) | ((p[1] >> 4) << 4) | (p[2] >> 4);
      counts[b] = (counts[b] ?? 0) + 1;
      for (let c = 0; c < 3; c++) {
        sums[b * 3 + c] = (sums[b * 3 + c] ?? 0) + p[c];
      }
    }
  }
  let best = 0;
  for (let b = 1; b < 4096; b++) {
    if ((counts[b] ?? 0) >= (counts[best] ?? 0)) {
      best = b;
    }
  }
  const count = Math.max(1, counts[best] ?? 0);
  return [Math.floor((sums[best * 3] ?? 0) / count), Math.floor((sums[best * 3 + 1] ?? 0) / count), Math.floor((sums[best * 3 + 2] ?? 0) / count)];
}

function mean(sums: Rgb, count: number): Rgb {
  const n = Math.max(1, count);
  return [Math.floor(sums[0] / n), Math.floor(sums[1] / n), Math.floor(sums[2] / n)];
}

function span(i: number, of: number, full: number): [number, number] {
  const from = Math.floor((i * full) / of);
  const to = Math.min(Math.max(Math.floor(((i + 1) * full) / of), from + 1), full);
  return [Math.min(from, full - 1), to];
}

export function shrink(image: Raster, widthIn: number, heightIn: number): Raster {
  const width = Math.max(1, widthIn);
  const height = Math.max(1, heightIn);
  const data = new Uint8Array(width * height * 4);
  const { width: w, height: h } = image;
  if (w === 0 || h === 0) {
    for (let i = 3; i < data.length; i += 4) {
      data[i] = 255;
    }
    return { width, height, data };
  }
  const fill = paper(image);
  for (let y = 0; y < height; y++) {
    const [y0, y1] = span(y, height, h);
    for (let x = 0; x < width; x++) {
      const [x0, x1] = span(x, width, w);
      let ink = 0;
      let total = 0;
      const sums: Rgb = [0, 0, 0];
      const all: Rgb = [0, 0, 0];
      for (let sy = y0; sy < y1; sy++) {
        for (let sx = x0; sx < x1; sx++) {
          const p = at(image, sx, sy);
          total += 1;
          all[0] += p[0];
          all[1] += p[1];
          all[2] += p[2];
          if (distance(p, fill) >= INK_DISTANCE) {
            ink += 1;
            sums[0] += p[0];
            sums[1] += p[1];
            sums[2] += p[2];
          }
        }
      }
      let out: Rgb;
      if (ink > 0 && ink * INK_SHARE >= total) {
        out = mean(sums, ink);
      } else if (distance(mean(all, total), fill) < INK_DISTANCE / 2) {
        out = fill;
      } else {
        out = mean(all, total);
      }
      data.set([out[0], out[1], out[2], 255], (y * width + x) * 4);
    }
  }
  return { width, height, data };
}
