import { attachmentId, embedsIn, type Embed } from "../../core/attachments";
import type { Open } from "../screens/open";

export type AtCaret = { lineStart: number; text: string; embed: Embed };

export function lineText(open: Open, line: number): string {
  const rope = open.editor.rope();
  if (line >= rope.lenLines()) {
    return "";
  }
  return rope.line(line).replace(/[\n\r]+$/u, "");
}

export function caretLine(open: Open): [number, number, string] {
  const rope = open.editor.rope();
  const line = rope.charToLine(Math.min(open.editor.selection().head, rope.lenChars()));
  return [line, rope.lineToChar(line), lineText(open, line)];
}

export function embedAtCaret(open: Open): AtCaret | null {
  const [, lineStart, text] = caretLine(open);
  const embed = embedsIn(text)[0];
  return embed === undefined ? null : { lineStart, text, embed };
}

export function fileLinks(line: string): [string, string][] {
  const embeds = embedsIn(line);
  const found: [string, string][] = [];
  let at = 0;
  for (;;) {
    const open = line.indexOf("[[file:", at);
    if (open < 0) {
      break;
    }
    const close = line.indexOf("]]", open + 2);
    if (close < 0) {
      break;
    }
    const inner = line.slice(open + 2, close);
    const bar = inner.indexOf("|");
    const target = bar < 0 ? inner : inner.slice(0, bar);
    const label = bar < 0 ? "" : inner.slice(bar + 1);
    if (!line.slice(0, open).endsWith("!") && attachmentId(target) !== null) {
      found.push([target, label]);
    }
    at = close;
  }
  at = 0;
  for (;;) {
    const open = line.indexOf("](", at);
    if (open < 0) {
      break;
    }
    const close = line.indexOf(")", open + 2);
    if (close < 0) {
      break;
    }
    const address = line.slice(open + 2, close).trim().split(/\s+/u)[0] ?? "";
    const from = line.lastIndexOf("[", open - 1);
    const label = from < 0 ? "" : line.slice(from + 1, open);
    const embedded = embeds.some((e) => e.start < open && open < e.end);
    if (!embedded && attachmentId(address) !== null) {
      found.push([address, label]);
    }
    at = close;
  }
  return found;
}

export function charsIn(text: string): number {
  return [...text].length;
}
