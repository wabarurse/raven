import { cc } from "bun:ffi";
import { mkdirSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { err, errorText, ok, type Result } from "../result";
import { CG_SOURCE } from "./cgSource";
import { heightFor, MAX_WIDTH, type Document, type PageRenderer } from "./types";

function compile() {
  const dir = join(tmpdir(), `raven-tui-cg-${String(process.getuid?.() ?? 0)}`);
  mkdirSync(dir, { recursive: true });
  const source = join(dir, "cg.c");
  writeFileSync(source, CG_SOURCE);
  return cc({
    source,
    symbols: {
      rv_ready: { args: [], returns: "i32" },
      rv_open: { args: ["ptr", "i64"], returns: "ptr" },
      rv_locked: { args: ["ptr"], returns: "i32" },
      rv_pages: { args: ["ptr"], returns: "i64" },
      rv_close: { args: ["ptr"], returns: "void" },
      rv_size: { args: ["ptr", "i64", "i32"], returns: "f64" },
      rv_render: { args: ["ptr", "i64", "i64", "i64", "ptr"], returns: "i32" },
    },
  }).symbols;
}

type Lib = ReturnType<typeof compile>;

let lib: Lib | null = null;
let failed: string | null = null;

function library(): Result<Lib, string> {
  if (lib !== null) {
    return ok(lib);
  }
  if (failed !== null) {
    return err(failed);
  }
  if (process.platform !== "darwin") {
    failed = "CoreGraphics is macOS only";
    return err(failed);
  }
  try {
    const made = compile();
    if (made.rv_ready() === 0) {
      failed = "CoreGraphics is not here";
      return err(failed);
    }
    lib = made;
    return ok(made);
  } catch (e) {
    failed = `CoreGraphics could not be loaded: ${errorText(e)}`;
    return err(failed);
  }
}

export const coreGraphics: PageRenderer = {
  name: "coregraphics",
  open(pdf: Uint8Array): Result<Document, string> {
    const got = library();
    if (!got.ok) {
      return got;
    }
    const l = got.data;
    const doc = l.rv_open(pdf, pdf.length);
    if (doc === null) {
      return err("not a pdf CoreGraphics reads");
    }
    if (l.rv_locked(doc) !== 0) {
      l.rv_close(doc);
      return err("the pdf is locked");
    }
    const pages = Number(l.rv_pages(doc));
    if (pages === 0) {
      l.rv_close(doc);
      return err("the pdf has no pages");
    }
    const size = (page: number): [number, number] | null => {
      if (page < 1 || page > pages) {
        return null;
      }
      return [l.rv_size(doc, page, 0), l.rv_size(doc, page, 1)];
    };
    return ok({
      pages: () => pages,
      pageSize: size,
      render(page: number, widthIn: number) {
        const s = size(page);
        if (s === null) {
          return err(`there is no page ${String(page)}`);
        }
        const width = Math.min(Math.max(widthIn, 1), MAX_WIDTH);
        const height = Math.min(heightFor(s, width), MAX_WIDTH * 4);
        const data = new Uint8Array(width * height * 4);
        const code = l.rv_render(doc, page, width, height, data);
        return code === 0 ? ok({ width, height, data }) : err("the page could not be read back");
      },
      close: () => l.rv_close(doc),
    });
  },
};
