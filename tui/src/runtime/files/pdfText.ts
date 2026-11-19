import type { getDocument } from "pdfjs-dist/legacy/build/pdf.mjs";
import { z } from "zod";
import { errorText } from "../../result";
import type { PdfText } from "../../app/attach/graphics";
import { emptyPdf } from "../../app/attach/graphics";

const Item = z.object({ str: z.string(), transform: z.array(z.number()), width: z.number(), height: z.number() });
const Ref = z.object({ num: z.number(), gen: z.number() });
const OutlineEntry = z.object({ title: z.string(), dest: z.unknown(), items: z.array(z.unknown()) });

export function tidyPage(page: string): string {
  const lines: string[] = [];
  for (const raw of page.split(/\r?\n/u)) {
    const line = raw.trimEnd();
    if (line === "" && (lines.length === 0 || lines[lines.length - 1] === "")) {
      continue;
    }
    lines.push(line);
  }
  while (lines.length > 0 && lines[lines.length - 1] === "") {
    lines.pop();
  }
  return lines.join("\n");
}

function pageText(items: unknown[], height: number): string {
  let out = "";
  let first = true;
  let lastEnd = 100000;
  let lastY = 0;
  for (const raw of items) {
    const item = Item.safeParse(raw);
    if (!item.success || item.data.str === "") {
      continue;
    }
    const [a = 1, b = 0, c = 0, d = 1, e = 0, f = 0] = item.data.transform;
    const size = Math.sqrt(Math.abs(Math.hypot(a, b) * Math.hypot(c, d)));
    const x = e;
    const y = height - f;
    if (!first) {
      if (Math.abs(y - lastY) > size * 1.5) {
        out += "\n";
      }
      if (x < lastEnd && Math.abs(y - lastY) > size * 0.5) {
        out += "\n";
      }
      if (x > lastEnd + size * 0.1) {
        out += " ";
      }
    }
    first = false;
    out += item.data.str;
    lastY = y;
    lastEnd = x + item.data.width;
  }
  return out;
}

type Doc = Awaited<ReturnType<typeof getDocument>["promise"]>;

async function pageOf(doc: Doc, dest: unknown): Promise<number | null> {
  try {
    const resolved: unknown = typeof dest === "string" ? await doc.getDestination(dest) : dest;
    if (!Array.isArray(resolved)) {
      return null;
    }
    const target: unknown = resolved[0];
    const ref = Ref.safeParse(target);
    if (ref.success) {
      return (await doc.getPageIndex(ref.data)) + 1;
    }
    return typeof target === "number" ? target + 1 : null;
  } catch {
    return null;
  }
}

async function outline(doc: Doc, items: unknown[], level: number, out: [string, number, number][]): Promise<void> {
  for (const raw of items) {
    const entry = OutlineEntry.safeParse(raw);
    if (!entry.success) {
      continue;
    }
    out.push([entry.data.title.trim(), (await pageOf(doc, entry.data.dest)) ?? 0, level]);
    await outline(doc, entry.data.items, level + 1, out);
  }
}

export async function pdfText(bytes: Uint8Array): Promise<{ ok: true; data: PdfText } | { ok: false; error: string }> {
  try {
    await import("./pdfSetup");
    const pdfjs = await import("pdfjs-dist/legacy/build/pdf.mjs");
    const task = pdfjs.getDocument({ data: bytes.slice(), verbosity: 0, disableFontFace: true });
    const doc = await task.promise;
    const pdf = emptyPdf();
    for (let i = 1; i <= doc.numPages; i++) {
      const page = await doc.getPage(i);
      const top = page.view[3] ?? 0;
      const content = await page.getTextContent();
      pdf.pages.push(tidyPage(pageText(content.items, top)));
    }
    const tree: unknown = await doc.getOutline();
    if (Array.isArray(tree)) {
      await outline(doc, tree, 1, pdf.outline);
    }
    await task.destroy();
    return { ok: true, data: pdf };
  } catch (e) {
    return { ok: false, error: `this pdf could not be read: ${errorText(e)}` };
  }
}
