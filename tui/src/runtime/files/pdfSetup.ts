import { createRequire } from "node:module";
import * as worker from "pdfjs-dist/legacy/build/pdf.worker.mjs";

class PlainMatrix {
  a = 1;
  b = 0;
  c = 0;
  d = 1;
  e = 0;
  f = 0;
  is2D = true;

  constructor(init: unknown = null) {
    if (Array.isArray(init) && init.length === 6 && init.every((v) => typeof v === "number")) {
      [this.a, this.b, this.c, this.d, this.e, this.f] = init;
    }
  }
}

function canvasLoads(): boolean {
  try {
    createRequire(import.meta.url)("@napi-rs/canvas");
    return true;
  } catch {
    return false;
  }
}

class PlainPath {}

if (!("DOMMatrix" in globalThis) && !canvasLoads()) {
  Object.defineProperty(globalThis, "DOMMatrix", { value: PlainMatrix, configurable: true, writable: true });
  Object.defineProperty(globalThis, "Path2D", { value: PlainPath, configurable: true, writable: true });
}

Object.defineProperty(globalThis, "pdfjsWorker", { value: worker, configurable: true, writable: true });
