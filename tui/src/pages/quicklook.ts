import { existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { decode } from "../core/image/decode";
import { onWhite } from "../core/image/raster";
import { err, ok, type Result } from "../result";
import { MAX_WIDTH, type Document, type PageRenderer } from "./types";

function isFile(path: string): boolean {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
}

export function quickLookRenderer(programIn: string | null = null): PageRenderer {
  const program = programIn ?? "/usr/bin/qlmanage";
  return {
    name: "qlmanage",
    open(pdf: Uint8Array): Result<Document, string> {
      if (!isFile(program)) {
        return err("qlmanage is not here");
      }
      const dir = mkdtempSync(join(tmpdir(), "raven-ql-"));
      const path = join(dir, "page.pdf");
      writeFileSync(path, pdf);
      return ok({
        pages: () => null,
        pageSize: () => null,
        render(page: number, width: number) {
          if (page !== 1) {
            return err("only page 1 can be shown without a pdf renderer");
          }
          const size = String(Math.min(Math.max(width, 1), MAX_WIDTH));
          const run = Bun.spawnSync([program, "-t", "-s", size, "-o", dir, path], { stdin: "ignore", stdout: "ignore", stderr: "ignore" });
          const png = join(dir, "page.pdf.png");
          if (run.exitCode !== 0 || !existsSync(png)) {
            return err("qlmanage made no thumbnail");
          }
          const bytes = new Uint8Array(readFileSync(png));
          rmSync(png, { force: true });
          const image = decode(bytes);
          return image.ok ? ok(onWhite(image.data)) : image;
        },
        close: () => rmSync(dir, { recursive: true, force: true }),
      });
    },
  };
}
