import { raster, resize, type Raster } from "../../src/core/image/raster";

export function decodeSixel(data: string): Raster | null {
  const palette: [number, number, number][] = Array.from({ length: 1024 }, () => [0, 0, 0]);
  const pixels: [number, number, [number, number, number]][] = [];
  let x = 0;
  let band = 0;
  let colour = 0;
  let width = 0;
  let height = 0;
  let declared: [number, number] | null = null;
  let i = 0;
  const number = (): number | null => {
    const start = i;
    while (i < data.length && /\d/u.test(data[i] ?? "")) {
      i++;
    }
    return i > start ? Number(data.slice(start, i)) : null;
  };
  const paint = (bits: number): void => {
    for (let bit = 0; bit < 6; bit++) {
      if ((bits & (1 << bit)) !== 0) {
        pixels.push([x, band * 6 + bit, palette[colour] ?? [0, 0, 0]]);
      }
    }
  };
  while (i < data.length) {
    const c = data[i] ?? "";
    const code = c.charCodeAt(0);
    if (c === '"') {
      i++;
      const values: number[] = [];
      for (;;) {
        values.push(number() ?? 0);
        if (data[i] === ";") {
          i++;
        } else {
          break;
        }
      }
      if (values.length >= 4) {
        declared = [values[2] ?? 0, values[3] ?? 0];
      }
    } else if (c === "#") {
      i++;
      const register = (number() ?? 0) % palette.length;
      const values: number[] = [];
      while (data[i] === ";") {
        i++;
        values.push(number() ?? 0);
      }
      if (values.length >= 4 && values[0] === 2) {
        const pct = (v: number): number => Math.floor((Math.min(v, 100) * 255 + 50) / 100);
        palette[register] = [pct(values[1] ?? 0), pct(values[2] ?? 0), pct(values[3] ?? 0)];
      }
      colour = register;
    } else if (c === "!") {
      i++;
      const count = number() ?? 1;
      const next = (data[i] ?? "").charCodeAt(0);
      if (next >= 0x3f && next <= 0x7e) {
        for (let n = 0; n < count; n++) {
          paint(next - 0x3f);
          x++;
        }
        i++;
      }
      width = Math.max(width, x);
    } else if (c === "$") {
      x = 0;
      i++;
    } else if (c === "-") {
      x = 0;
      band++;
      i++;
    } else if (code >= 0x3f && code <= 0x7e) {
      paint(code - 0x3f);
      x++;
      width = Math.max(width, x);
      i++;
    } else {
      i++;
    }
    height = Math.max(height, band * 6 + 6);
  }
  const [w, h] = declared !== null && declared[0] > 0 && declared[1] > 0 ? declared : [width, height];
  if (w === 0 || h === 0) {
    return null;
  }
  const image = raster(w, h, [0, 0, 0, 0]);
  for (const [px, py, [r, g, b]] of pixels) {
    if (px < w && py < h) {
      image.data.set([r, g, b, 255], (py * w + px) * 4);
    }
  }
  return image;
}

export function meanDifference(got: Raster, wantIn: Raster): number {
  const want = resize(wantIn, got.width, got.height);
  let total = 0;
  let count = 0;
  for (let p = 0; p < got.width * got.height; p++) {
    if ((got.data[p * 4 + 3] ?? 0) === 0) {
      continue;
    }
    for (let c = 0; c < 3; c++) {
      total += Math.abs((got.data[p * 4 + c] ?? 0) - (want.data[p * 4 + c] ?? 0));
    }
    count += 3;
  }
  return count === 0 ? Number.MAX_VALUE : total / count;
}
