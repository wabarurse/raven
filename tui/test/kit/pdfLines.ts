import { getDocument } from "pdfjs-dist/legacy/build/pdf.mjs";
import { z } from "zod";

const Item = z.object({ str: z.string(), transform: z.array(z.number()) });

export async function pdfLines(bytes: Uint8Array): Promise<string[]> {
  const task = getDocument({ data: bytes.slice(), verbosity: 0, disableFontFace: true });
  const doc = await task.promise;
  const lines: string[] = [];
  for (let p = 1; p <= doc.numPages; p++) {
    const content = await (await doc.getPage(p)).getTextContent();
    const byY = new Map<number, string[]>();
    for (const raw of content.items) {
      const item = Item.safeParse(raw);
      if (!item.success || item.data.str.trim() === "") {
        continue;
      }
      const y = Math.round(item.data.transform[5] ?? 0);
      byY.set(y, [...(byY.get(y) ?? []), item.data.str]);
    }
    for (const y of [...byY.keys()].sort((a, b) => b - a)) {
      lines.push((byY.get(y) ?? []).join("").replace(/\s+/gu, " ").trim());
    }
  }
  await task.destroy();
  return lines;
}
