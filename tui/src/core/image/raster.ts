const f = Math.fround;

export type Raster = { width: number; height: number; data: Uint8Array };

export function raster(width: number, height: number, fill: readonly [number, number, number, number] = [0, 0, 0, 255]): Raster {
  const data = new Uint8Array(width * height * 4);
  for (let i = 0; i < width * height; i++) {
    data.set(fill, i * 4);
  }
  return { width, height, data };
}

export function pixel(r: Raster, x: number, y: number): [number, number, number, number] {
  const i = (y * r.width + x) * 4;
  return [r.data[i] ?? 0, r.data[i + 1] ?? 0, r.data[i + 2] ?? 0, r.data[i + 3] ?? 0];
}

function triangle(x: number): number {
  const a = Math.abs(x);
  return a < 1 ? f(1 - a) : 0;
}

function weights(size: number, newSize: number, out: number): [number, number[]] {
  const ratio = f(size / newSize);
  const sratio = ratio < 1 ? 1 : ratio;
  const support = f(1 * sratio);
  const input = f(f(out + 0.5) * ratio);
  const left = Math.min(Math.max(Math.floor(f(input - support)), 0), size - 1);
  const right = Math.min(Math.max(Math.ceil(f(input + support)), left + 1), size);
  const centre = f(input - 0.5);
  const ws: number[] = [];
  let sum = 0;
  for (let i = left; i < right; i++) {
    const w = triangle(f(f(i - centre) / sratio));
    ws.push(w);
    sum = f(sum + w);
  }
  return [left, ws.map((w) => f(w / sum))];
}

function vertical(src: Raster, newHeight: number): Float32Array {
  const out = new Float32Array(src.width * newHeight * 4);
  for (let y = 0; y < newHeight; y++) {
    const [left, ws] = weights(src.height, newHeight, y);
    for (let x = 0; x < src.width; x++) {
      let t0 = 0;
      let t1 = 0;
      let t2 = 0;
      let t3 = 0;
      for (let i = 0; i < ws.length; i++) {
        const w = ws[i] ?? 0;
        const at = ((left + i) * src.width + x) * 4;
        t0 = f(t0 + f((src.data[at] ?? 0) * w));
        t1 = f(t1 + f((src.data[at + 1] ?? 0) * w));
        t2 = f(t2 + f((src.data[at + 2] ?? 0) * w));
        t3 = f(t3 + f((src.data[at + 3] ?? 0) * w));
      }
      const o = (y * src.width + x) * 4;
      out[o] = t0;
      out[o + 1] = t1;
      out[o + 2] = t2;
      out[o + 3] = t3;
    }
  }
  return out;
}

function horizontal(tmp: Float32Array, width: number, height: number, newWidth: number): Raster {
  const out = new Uint8Array(newWidth * height * 4);
  for (let x = 0; x < newWidth; x++) {
    const [left, ws] = weights(width, newWidth, x);
    for (let y = 0; y < height; y++) {
      const o = (y * newWidth + x) * 4;
      for (let c = 0; c < 4; c++) {
        let t = 0;
        for (let i = 0; i < ws.length; i++) {
          t = f(t + f((tmp[(y * width + left + i) * 4 + c] ?? 0) * (ws[i] ?? 0)));
        }
        out[o + c] = Math.round(Math.min(Math.max(t, 0), 255));
      }
    }
  }
  return { width: newWidth, height, data: out };
}

export function resize(src: Raster, width: number, height: number): Raster {
  if (src.width === 0 || src.height === 0) {
    return raster(width, height, [0, 0, 0, 0]);
  }
  if (width === src.width && height === src.height) {
    return { width, height, data: src.data.slice() };
  }
  return horizontal(vertical(src, height), src.width, height, width);
}

export function crop(src: Raster, x: number, y: number, width: number, height: number): Raster {
  const w = Math.max(0, Math.min(width, src.width - x));
  const h = Math.max(0, Math.min(height, src.height - y));
  const out = new Uint8Array(w * h * 4);
  for (let row = 0; row < h; row++) {
    const from = ((y + row) * src.width + x) * 4;
    out.set(src.data.subarray(from, from + w * 4), row * w * 4);
  }
  return { width: w, height: h, data: out };
}

export function onWhite(src: Raster): Raster {
  const data = src.data.slice();
  for (let i = 0; i < data.length; i += 4) {
    const a = data[i + 3] ?? 255;
    if (a < 255) {
      for (let c = 0; c < 3; c++) {
        data[i + c] = Math.floor(((data[i + c] ?? 0) * a + 255 * (255 - a)) / 255);
      }
      data[i + 3] = 255;
    }
  }
  return { width: src.width, height: src.height, data };
}

function blend(bg: Uint8Array, at: number, fg: Uint8Array, from: number): void {
  const fa8 = fg[from + 3] ?? 0;
  if (fa8 === 0) {
    return;
  }
  if (fa8 === 255) {
    bg.set(fg.subarray(from, from + 4), at);
    return;
  }
  const n = (v: number | undefined): number => f((v ?? 0) / 255);
  const ba = n(bg[at + 3]);
  const fa = n(fa8);
  const alpha = f(f(ba + fa) - f(ba * fa));
  if (alpha === 0) {
    return;
  }
  for (let c = 0; c < 3; c++) {
    const out = f(f(f(n(fg[from + c]) * fa) + f(f(n(bg[at + c]) * ba) * f(1 - fa))) / alpha);
    bg[at + c] = Math.trunc(f(255 * out));
  }
  bg[at + 3] = Math.trunc(f(255 * alpha));
}

export function overlay(bottom: Raster, top: Raster): Raster {
  const data = bottom.data.slice();
  const w = Math.min(bottom.width, top.width);
  const h = Math.min(bottom.height, top.height);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      blend(data, (y * bottom.width + x) * 4, top.data, (y * top.width + x) * 4);
    }
  }
  return { width: bottom.width, height: bottom.height, data };
}
