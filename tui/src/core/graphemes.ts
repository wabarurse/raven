const segmenter = new Intl.Segmenter("en", { granularity: "grapheme" });

function simple(text: string): boolean {
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i);
    if (c >= 0x300 || c === 13) {
      return false;
    }
  }
  return true;
}

export function graphemes(text: string): string[] {
  if (simple(text)) {
    return text.split("");
  }
  const out: string[] = [];
  for (const s of segmenter.segment(text)) {
    out.push(s.segment);
  }
  return out;
}

export function graphemeWidth(g: string): number {
  if (g.length === 1) {
    const c = g.charCodeAt(0);
    if (c >= 0x20 && c < 0x7f) {
      return 1;
    }
  }
  return Bun.stringWidth(g);
}
