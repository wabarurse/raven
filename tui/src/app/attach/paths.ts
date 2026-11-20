import { attachmentKind, inferredMime } from "../../core/attachments";

function hex(b: number): number | null {
  const c = String.fromCharCode(b);
  return /^[0-9a-fA-F]$/u.test(c) ? parseInt(c, 16) : null;
}

export function percentDecode(text: string): string {
  const bytes = new TextEncoder().encode(text);
  const out: number[] = [];
  let at = 0;
  while (at < bytes.length) {
    const high = at + 2 < bytes.length ? hex(bytes[at + 1] ?? 0) : null;
    const low = at + 2 < bytes.length ? hex(bytes[at + 2] ?? 0) : null;
    if (bytes[at] === 0x25 && high !== null && low !== null) {
      out.push(high * 16 + low);
      at += 3;
    } else {
      out.push(bytes[at] ?? 0);
      at += 1;
    }
  }
  return new TextDecoder().decode(new Uint8Array(out));
}

function alphanumeric(c: string): boolean {
  return /^[\p{L}\p{N}]$/u.test(c);
}

export function cleanPath(input: string): string {
  let text = input.trim();
  const quoted = (q: string): boolean => text.length >= 2 && text.startsWith(q) && text.endsWith(q);
  if (quoted("'") || quoted('"')) {
    text = text.slice(1, -1);
  }
  if (text.startsWith("file://")) {
    const rest = text.slice(7);
    return percentDecode(rest.startsWith("localhost") ? rest.slice(9) : rest);
  }
  const chars = [...text];
  let out = "";
  for (let i = 0; i < chars.length; i++) {
    const c = chars[i] ?? "";
    const next = chars[i + 1];
    if (c === "\\" && next !== undefined && !alphanumeric(next)) {
      out += next;
      i += 1;
    } else {
      out += c;
    }
  }
  return out;
}

function splitWords(text: string): string[] {
  const words: string[] = [];
  let word = "";
  let quote: string | null = null;
  const chars = [...text];
  for (let i = 0; i < chars.length; i++) {
    const c = chars[i] ?? "";
    if (quote !== null && c === quote) {
      word += c;
      quote = null;
    } else if (quote === null && (c === "'" || c === '"')) {
      word += c;
      quote = c;
    } else if (quote === null && c === "\\") {
      word += c;
      const next = chars[i + 1];
      if (next !== undefined) {
        word += next;
        i += 1;
      }
    } else if (quote === null && /^\s$/u.test(c)) {
      if (word !== "") {
        words.push(word);
        word = "";
      }
    } else {
      word += c;
    }
  }
  if (word !== "") {
    words.push(word);
  }
  return words;
}

function isPath(path: string): boolean {
  const rooted = path.startsWith("/") || path.startsWith("~/");
  const name = path.slice(path.lastIndexOf("/") + 1);
  return rooted && !path.includes("\n") && attachmentKind(inferredMime(name, ""), name) !== null;
}

export function pastedPaths(pasted: string): string[] | null {
  const trimmed = pasted.trim();
  if (trimmed === "" || new TextEncoder().encode(trimmed).length > 8192) {
    return null;
  }
  const one = cleanPath(trimmed);
  if (isPath(one)) {
    return [one];
  }
  const words = splitWords(trimmed).map(cleanPath);
  return words.length > 1 && words.every(isPath) ? words : null;
}

export function dirOf(typed: string): [string, string] {
  const slash = typed.lastIndexOf("/");
  return slash < 0 ? ["", typed] : [typed.slice(0, slash + 1), typed.slice(slash + 1)];
}

export function commonPrefix(names: string[]): string {
  const first = names[0];
  if (first === undefined) {
    return "";
  }
  const a = [...first];
  let common = a.length;
  for (const name of names.slice(1)) {
    const b = [...name];
    let n = 0;
    while (n < a.length && n < b.length && a[n] === b[n]) {
      n++;
    }
    common = Math.min(common, n);
  }
  return a.slice(0, common).join("");
}
