import { caret } from "../core/editor/core";
import { normalizeNewlines } from "../core/editor/history";
import { chars } from "../core/rope";
import type { Open } from "./screens/open";

export const TITLE_CHARS = 60;

export function pulled(open: Open, textIn: string): void {
  const text = normalizeNewlines(textIn);
  const old = chars(open.editor.text());
  const next = chars(text);
  let prefix = 0;
  while (prefix < old.length && prefix < next.length && old[prefix] === next[prefix]) {
    prefix += 1;
  }
  let suffix = 0;
  while (suffix < old.length - prefix && suffix < next.length - prefix && old[old.length - 1 - suffix] === next[next.length - 1 - suffix]) {
    suffix += 1;
  }
  const insert = next.slice(prefix, next.length - suffix).join("");
  const headBefore = open.editor.selection().head;
  const removed = old.length - suffix - prefix;
  open.editor.apply({ edits: [{ at: prefix, remove: removed, insert }], group: "new", cursor: headBefore });
  const len = open.editor.lenChars();
  const added = next.length - suffix - prefix;
  let head: number;
  if (headBefore <= prefix) {
    head = headBefore;
  } else if (headBefore >= prefix + removed) {
    head = headBefore - removed + added;
  } else {
    head = prefix;
  }
  open.editor.setSelection(caret(Math.min(head, len)));
  open.savedRevision = open.editor.revision();
}

export function putBack(open: Open, text: string): void {
  if (open.editor.text() !== normalizeNewlines(text)) {
    pulled(open, text);
  }
  open.dirtyAt = null;
  open.inFlight = null;
  open.savedRevision = open.editor.revision();
}

function isControl(c: string): boolean {
  const cp = c.codePointAt(0) ?? 0;
  return cp < 0x20 || (cp >= 0x7f && cp < 0xa0);
}

export function shortenTitle(title: string): string {
  const clean = chars(title)
    .map((c) => (isControl(c) ? " " : c))
    .join("")
    .split(/\s+/u)
    .filter((w) => w !== "")
    .join(" ");
  if (chars(clean).length <= TITLE_CHARS) {
    return clean;
  }
  let cut = chars(clean).slice(0, TITLE_CHARS - 1).join("");
  const at = cut.lastIndexOf(" ");
  if (at !== -1 && Buffer.byteLength(cut.slice(0, at), "utf8") > TITLE_CHARS / 2) {
    cut = cut.slice(0, at);
  }
  return `${cut.trimEnd()}\u2026`;
}
