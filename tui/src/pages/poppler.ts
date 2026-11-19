import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { decode } from "../core/image/decode";
import { onWhite } from "../core/image/raster";
import { err, ok, type Result } from "../result";
import { MAX_WIDTH, onPath, type Document, type PageRenderer } from "./types";

export function parseInfo(text: string): [number | null, [number, number][]] {
  let pages: number | null = null;
  const sizes: [number, number][] = [];
  for (const line of text.split("\n")) {
    if (line.startsWith("Pages:")) {
      const n = Number.parseInt(line.slice(6).trim(), 10);
      pages = Number.isNaN(n) || String(n) !== line.slice(6).trim() ? null : n;
    } else if (line.startsWith("Page ") && line.includes("size:")) {
      const rest = line.slice(line.indexOf("size:") + 5);
      const words = rest.trim().split(/\s+/u);
      const w = Number.parseFloat(words[0] ?? "");
      const h = Number.parseFloat(words[2] ?? "");
      const r = rest.includes("rotated") ? Number.parseInt((rest.slice(rest.indexOf("rotated") + 7).trim().split(/\s+/u)[0] ?? ""), 10) : 0;
      const rotated = Number.isNaN(r) ? 0 : r;
      if (!Number.isNaN(w) && !Number.isNaN(h)) {
        sizes.push((((rotated % 180) + 180) % 180) === 90 ? [h, w] : [w, h]);
      }
    }
  }
  return [pages, sizes];
}

export function poppler(dir: string | null = null): PageRenderer {
  const program = (name: string): string => (dir === null ? name : join(dir, name));
  return {
    name: "pdftoppm",
    open(pdf: Uint8Array): Result<Document, string> {
      if (dir === null && !onPath("pdftoppm")) {
        return err("pdftoppm is not installed");
      }
      const tmp = mkdtempSync(join(tmpdir(), "raven-page-"));
      const file = join(tmp, "page.pdf");
      writeFileSync(file, pdf);
      let info = "";
      try {
        const out = Bun.spawnSync([program("pdfinfo"), "-f", "1", "-l", "100000", file], { stdin: "ignore", stderr: "ignore" });
        info = out.exitCode === 0 ? out.stdout.toString() : "";
      } catch {
        info = "";
      }
      const [pages, sizes] = parseInfo(info);
      return ok({
        pages: () => pages ?? (sizes.length > 0 ? sizes.length : null),
        pageSize: (page: number) => (page < 1 ? null : (sizes[page - 1] ?? null)),
        render(page: number, widthIn: number) {
          const width = Math.min(Math.max(widthIn, 1), MAX_WIDTH);
          const outDir = mkdtempSync(join(tmpdir(), "raven-pageout-"));
          const prefix = join(outDir, "page");
          try {
            const n = String(page);
            const run = Bun.spawnSync([program("pdftoppm"), "-f", n, "-l", n, "-scale-to-x", String(width), "-scale-to-y", "-1", "-png", "-singlefile", file, prefix], { stdin: "ignore", stdout: "ignore", stderr: "ignore" });
            if (run.exitCode !== 0) {
              return err(`pdftoppm could not render page ${n}`);
            }
            const image = decode(new Uint8Array(readFileSync(`${prefix}.png`)));
            return image.ok ? ok(onWhite(image.data)) : image;
          } catch (e) {
            return err(`pdftoppm did not run: ${String(e)}`);
          } finally {
            rmSync(outDir, { recursive: true, force: true });
          }
        },
        close: () => rmSync(tmp, { recursive: true, force: true }),
      });
    },
  };
}
