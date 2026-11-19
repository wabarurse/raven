import { encodePng } from "../../src/core/image/png";
import { raster, type Raster } from "../../src/core/image/raster";

export const PAPER: [number, number, number] = [225, 236, 228];
export const RULE: [number, number, number] = [205, 216, 210];
export const INK: [number, number, number] = [24, 28, 40];

export function writtenPage(width: number, height: number): Raster {
  const page = raster(width, height, [PAPER[0], PAPER[1], PAPER[2], 255]);
  const put = (x: number, y: number, c: [number, number, number]): void => {
    page.data.set([c[0], c[1], c[2], 255], (y * width + x) * 4);
  };
  const thick = Math.max(1, Math.floor(width / 300));
  const step = Math.max(2, Math.floor(height / 20));
  for (let y = step; y < height; y += step) {
    for (let x = 0; x < width; x++) {
      put(x, y, RULE);
    }
  }
  const dot = (x: number, y: number): void => {
    for (let dx = 0; dx < thick; dx++) {
      for (let dy = 0; dy < thick; dy++) {
        const px = Math.max(0, Math.trunc(x)) + dx;
        const py = Math.max(0, Math.trunc(y)) + dy;
        if (px < width && py < height) {
          put(px, py, INK);
        }
      }
    }
  };
  const w = width;
  const h = height;
  for (let line = 0; line < 3; line++) {
    const base = h * (0.15 + 0.1 * line);
    for (let x = w * 0.1; x < w * 0.88; x += 0.25) {
      dot(x, base + h * 0.018 * Math.sin(x / (w * 0.02)));
    }
  }
  for (let t = 0; t < 1; t += 0.0005) {
    dot(w * (0.15 + 0.35 * t), h * (0.55 + 0.3 * t));
  }
  for (let a = 0; a < Math.PI * 2; a += 0.001) {
    dot(w * 0.7 + w * 0.15 * Math.cos(a), h * 0.7 + w * 0.15 * Math.sin(a));
  }
  return page;
}

export function writtenPagePng(width: number, height: number): Uint8Array {
  return encodePng(writtenPage(width, height));
}
