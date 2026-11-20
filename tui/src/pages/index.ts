import { err, ok, type Result } from "../result";
import { coreGraphics } from "./coregraphics";
import { poppler } from "./poppler";
import { quickLookRenderer } from "./quicklook";
import type { Document, PageRenderer } from "./types";

export function chain(only: string | null): PageRenderer[] {
  const all: PageRenderer[] = process.platform === "darwin" ? [coreGraphics, poppler(), quickLookRenderer()] : [poppler()];
  return only === null ? all : all.filter((r) => r.name === only);
}

export function openPdf(renderers: PageRenderer[], pdf: Uint8Array): Result<[string, Document], string> {
  const why: string[] = [];
  for (const r of renderers) {
    const opened = r.open(pdf);
    if (opened.ok) {
      return ok([r.name, opened.data]);
    }
    why.push(`${r.name}: ${opened.error}`);
  }
  return err(why.length === 0 ? "no pdf renderer on this system" : why.join("; "));
}
