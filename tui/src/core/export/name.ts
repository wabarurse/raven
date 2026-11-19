import { collapseJsSpace, jsTrim } from "../text";

export function sanitizeFileName(name: string): string {
  const cleaned = collapseJsSpace(name.replace(/[/\\?%*:|"<>]/g, ""));
  let out = "";
  let units = 0;
  for (const c of jsTrim(cleaned)) {
    units += c.length;
    if (units > 80) {
      break;
    }
    out += c;
  }
  return out === "" ? "note" : out;
}
