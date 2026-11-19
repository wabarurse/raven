import { imageInfo, NativeImage } from "@opentui/core";
import { err, errorText, ok, type Result } from "../../result";
import { resize, type Raster } from "./raster";

export function decode(bytes: Uint8Array): Result<Raster, string> {
  let image: NativeImage | null = null;
  try {
    image = NativeImage.decode(bytes);
    const raw = image.raw("rgba8");
    const row = raw.width * 4;
    const data = new Uint8Array(row * raw.height);
    for (let y = 0; y < raw.height; y++) {
      data.set(raw.data.subarray(y * raw.stride, y * raw.stride + row), y * row);
    }
    return ok({ width: raw.width, height: raw.height, data });
  } catch (e) {
    return err(`this picture could not be read: ${errorText(e)}`);
  } finally {
    if (image !== null) {
      image.dispose();
    }
  }
}

export function dimensions(bytes: Uint8Array): Result<[number, number], string> {
  try {
    const info = imageInfo(bytes);
    return ok([info.width, info.height]);
  } catch (e) {
    return err(`this picture could not be read: ${errorText(e)}`);
  }
}

export function fastResize(src: Raster, width: number, height: number): Raster {
  if (src.width === width && src.height === height) {
    return src;
  }
  let image: NativeImage | null = null;
  let scaled: NativeImage | null = null;
  try {
    image = NativeImage.fromRgba(src.data, src.width, src.height);
    scaled = image.resize({ width, height, kernel: "triangle" });
    const raw = scaled.raw("rgba8");
    const row = raw.width * 4;
    const data = new Uint8Array(row * raw.height);
    for (let y = 0; y < raw.height; y++) {
      data.set(raw.data.subarray(y * raw.stride, y * raw.stride + row), y * row);
    }
    return { width: raw.width, height: raw.height, data };
  } catch {
    return resize(src, width, height);
  } finally {
    if (scaled !== null) {
      scaled.dispose();
    }
    if (image !== null) {
      image.dispose();
    }
  }
}
