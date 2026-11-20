export const MAX_VIDEO_BYTES = 64 * 1024 * 1024;
export const VIDEO_TOO_LARGE = "videos must be 64 mb or smaller.";
export const MIN_EMBED_PX = 80;
export const BAD_FILE_NAME = "use a file name without slashes or control characters.";
export const FILE_GONE = "this attachment is unavailable.";
export const UNAVAILABLE = "attachment unavailable. retry when connected.";
export const PDF_MARK = "\u{1f4c4}";

export type Kind = "image" | "video" | "pdf";

const TYPES: ReadonlyArray<readonly [string, string]> = [
  ["pdf", "application/pdf"],
  ["png", "image/png"],
  ["jpg", "image/jpeg"],
  ["jpeg", "image/jpeg"],
  ["gif", "image/gif"],
  ["webp", "image/webp"],
  ["svg", "image/svg+xml"],
  ["avif", "image/avif"],
  ["mp4", "video/mp4"],
  ["m4v", "video/mp4"],
  ["mov", "video/quicktime"],
  ["webm", "video/webm"],
  ["ogv", "video/ogg"],
];

function isSpace(c: string): boolean {
  return /^\s$/u.test(c) || c === "\ufeff";
}

function trimSpace(s: string): string {
  return s.replace(/^[\s\ufeff]+|[\s\ufeff]+$/gu, "");
}

export function inferredMime(name: string, mime: string): string {
  if (mime !== "" && mime.toLowerCase() !== "application/octet-stream") {
    return mime.toLowerCase();
  }
  const path = name.split(/[?#]/)[0] ?? "";
  const dot = path.lastIndexOf(".");
  const ext = (dot >= 0 ? path.slice(dot + 1) : path).toLowerCase();
  return TYPES.find(([known]) => known === ext)?.[1] ?? "application/octet-stream";
}

export function attachmentKind(mime: string, name: string): Kind | null {
  const m = inferredMime(name, mime);
  if (m.startsWith("video/")) {
    return "video";
  }
  if (m.startsWith("image/")) {
    return "image";
  }
  if (m === "application/pdf") {
    return "pdf";
  }
  return null;
}

export type EmbedAlt = { label: string; width: number | null; height: number | null };

function number(digits: string): number | null {
  if (digits === "" || !/^[0-9]+$/.test(digits)) {
    return null;
  }
  const n = Number(digits);
  return n > 4294967295 ? 4294967295 : n;
}

export function parseEmbedAlt(alt: string): EmbedAlt {
  const none: EmbedAlt = { label: alt, width: null, height: null };
  const pipe = alt.lastIndexOf("|");
  if (pipe < 0) {
    return none;
  }
  const suffix = trimSpace(alt.slice(pipe + 1));
  const x = suffix.indexOf("x");
  const widthText = x >= 0 ? suffix.slice(0, x) : suffix;
  const heightText = x >= 0 ? suffix.slice(x + 1) : null;
  const width = number(widthText);
  if (width === null || width <= 0) {
    return none;
  }
  let height: number | null = null;
  if (heightText !== null) {
    const h = number(heightText);
    if (h === null || h <= 0) {
      return none;
    }
    height = h;
  }
  return { label: alt.slice(0, pipe).replace(/[\s\ufeff]+$/u, ""), width, height };
}

export function formatEmbedAlt(label: string, width: number | null, height: number | null): string {
  const w = width !== null && width > 0 ? width : null;
  const h = height !== null && height > 0 ? height : null;
  if (w === null) {
    return label;
  }
  if (h === null) {
    return `${label}|${String(w)}`;
  }
  return `${label}|${String(w)}x${String(h)}`;
}

export function withEmbedSize(markdown: string, width: number | null, height: number | null): string {
  if (markdown.startsWith("![[file:") && markdown.endsWith("]]")) {
    const inner = markdown.slice(8, -2);
    if (inner !== "" && !inner.startsWith("|")) {
      const bar = inner.indexOf("|");
      const target = bar >= 0 ? inner.slice(0, bar) : inner;
      const alt = bar >= 0 ? inner.slice(bar + 1) : "";
      if (!target.includes("]") && !alt.includes("]")) {
        const label = parseEmbedAlt(alt).label;
        return `![[file:${target}|${formatEmbedAlt(label, width, height)}]]`;
      }
    }
  }
  if (!markdown.startsWith("![")) {
    return markdown;
  }
  const rest = markdown.slice(2);
  const close = rest.indexOf("]");
  if (close < 0 || !rest.slice(close + 1).startsWith("(")) {
    return markdown;
  }
  const label = parseEmbedAlt(rest.slice(0, close)).label;
  return `![${formatEmbedAlt(label, width, height)}]${rest.slice(close + 1)}`;
}

export function stableFileUrl(base: string, id: string): string {
  return `${base}/api/files/${id}/content`;
}

export function stableThumbnailUrl(base: string, id: string): string {
  return `${base}/api/files/${id}/thumbnail`;
}

function isWord(c: string | undefined): boolean {
  return c !== undefined && /^[A-Za-z0-9_-]$/.test(c);
}

export function attachmentId(url: string): string | null {
  if (url.startsWith("file:")) {
    const rest = url.slice(5);
    let end = 0;
    while (end < rest.length && isWord(rest[end])) {
      end++;
    }
    if (end > 0 && (end === rest.length || rest[end] === "#")) {
      return rest.slice(0, end);
    }
  }
  const lower = url.toLowerCase();
  let from = 0;
  for (;;) {
    const at = lower.indexOf("files/", from);
    if (at < 0) {
      return null;
    }
    from = at + 1;
    if (at === 0 || lower[at - 1] !== "/") {
      continue;
    }
    const idStart = at + 6;
    let idLen = 0;
    while (isWord(lower[idStart + idLen])) {
      idLen++;
    }
    if (idStart + idLen >= lower.length && idLen > 0) {
      continue;
    }
    if (idLen === 0) {
      continue;
    }
    const after = lower.slice(idStart + idLen);
    if (!after.startsWith("/")) {
      continue;
    }
    const tail = after.slice(1);
    let nameLen: number;
    if (tail.startsWith("content")) {
      nameLen = 7;
    } else if (tail.startsWith("original.")) {
      let extLen = 0;
      while (/^[a-z0-9]$/.test(tail[9 + extLen] ?? "")) {
        extLen++;
      }
      if (extLen === 0) {
        continue;
      }
      nameLen = 9 + extLen;
    } else {
      continue;
    }
    const next = tail[nameLen];
    if (next === undefined || next === "?" || next === "#") {
      return url.slice(idStart, idStart + idLen);
    }
  }
}

export type Position = { page: number; selection: [number, number] | null; text: string | null };

export function pagePosition(page: number): Position {
  return { page, selection: null, text: null };
}

function formEncode(text: string): string {
  let out = "";
  for (const byte of new TextEncoder().encode(text)) {
    const c = String.fromCharCode(byte);
    if (/^[A-Za-z0-9*\-._]$/.test(c)) {
      out += c;
    } else if (c === " ") {
      out += "+";
    } else {
      out += `%${byte.toString(16).toUpperCase().padStart(2, "0")}`;
    }
  }
  return out;
}

function formDecode(text: string): string {
  const bytes = new TextEncoder().encode(text);
  const out: number[] = [];
  const hex = (b: number | undefined): number | null => {
    if (b === undefined) {
      return null;
    }
    const v = parseInt(String.fromCharCode(b), 16);
    return Number.isNaN(v) ? null : v;
  };
  for (let at = 0; at < bytes.length; at++) {
    const b = bytes[at] ?? 0;
    const h1 = hex(bytes[at + 1]);
    const h2 = hex(bytes[at + 2]);
    if (b === 43) {
      out.push(32);
    } else if (b === 37 && at + 2 < bytes.length && h1 !== null && h2 !== null) {
      out.push(h1 * 16 + h2);
      at += 2;
    } else {
      out.push(b);
    }
  }
  return new TextDecoder().decode(new Uint8Array(out));
}

function plain(digits: string): number | null {
  if (digits === "" || !/^[0-9]+$/.test(digits)) {
    return null;
  }
  const n = Number(digits);
  return n > 4294967295 ? null : n;
}

export function attachmentPosition(url: string): Position {
  const hash = url.indexOf("#");
  const fragment = hash >= 0 ? url.slice(hash + 1) : "";
  const param = (name: string): string | null => {
    for (const pair of fragment.split("&")) {
      const eq = pair.indexOf("=");
      const key = eq >= 0 ? pair.slice(0, eq) : pair;
      const value = eq >= 0 ? pair.slice(eq + 1) : "";
      if (formDecode(key) === name) {
        return formDecode(value);
      }
    }
    return null;
  };
  const pageText = param("page");
  const pageNum = pageText === null ? null : plain(pageText);
  const page = pageNum !== null && pageNum > 0 ? pageNum : 1;
  let selection: [number, number] | null = null;
  const sel = param("selection");
  if (sel !== null) {
    const comma = sel.indexOf(",");
    if (comma >= 0) {
      const a = plain(sel.slice(0, comma));
      const b = plain(sel.slice(comma + 1));
      if (a !== null && b !== null && b > a) {
        selection = [a, b];
      }
    }
  }
  const text = param("text");
  return { page, selection, text: text !== null && text !== "" ? text : null };
}

export function cleanLabel(name: string): string {
  const spaced = Array.from(name)
    .map((c) => ("[]|\r\n".includes(c) ? " " : c))
    .join("");
  return trimSpace(spaced);
}

export function attachmentLink(src: string, label: string, position: Position | null): string {
  const params: string[] = [];
  if (position !== null) {
    params.push(`page=${String(position.page)}`);
    if (position.selection !== null) {
      params.push(`selection=${formEncode(`${String(position.selection[0])},${String(position.selection[1])}`)}`);
    }
    if (position.text !== null && position.text !== "") {
      params.push(`text=${formEncode(position.text)}`);
    }
  }
  const suffix = params.length === 0 ? "" : `#${params.join("&")}`;
  let shown = cleanLabel(label);
  if (position !== null) {
    shown += `, page ${String(position.page)}`;
  }
  const id = attachmentId(src);
  if (id !== null) {
    return `[[file:${id}${suffix}|${shown}]]`;
  }
  return `[${shown}](${src.split("#")[0] ?? ""}${suffix})`;
}

export function quoteWithLink(text: string, link: string): string {
  return `> ${text.replaceAll("\n", "\n> ")}\n\n${link}`;
}

export function attachmentMarkdown(name: string, url: string, mime: string): string {
  const label = cleanLabel(name);
  let encoded = "";
  for (const c of url) {
    if (isSpace(c)) {
      for (const byte of new TextEncoder().encode(c)) {
        encoded += `%${byte.toString(16).toUpperCase().padStart(2, "0")}`;
      }
    } else {
      encoded += c;
    }
  }
  if (attachmentKind(mime, name) === "video") {
    return `![${label}](${encoded} "video")`;
  }
  const isPdf = mime === "application/pdf" || name.toLowerCase().endsWith(".pdf");
  return isPdf ? `![${PDF_MARK} ${label}](${encoded} "open:${encoded}")` : `![${label}](${encoded})`;
}

export function uploadPlaceholder(token: string, name: string): string {
  return `<!--upload:${token}-->![Uploading ${name}…]()\n`;
}

export function uploadFailed(name: string, reason: string): string {
  const r = reason === "" ? "" : `: ${reason}`;
  const label = Array.from(`upload failed: ${name}${r}`)
    .map((c) => ("[]\r\n".includes(c) ? " " : c))
    .join("");
  return `![${label}]()\n`;
}

export type FileNameResult = { ok: true; data: string } | { ok: false; error: string };

export function validFileName(name: string): FileNameResult {
  const trimmed = trimSpace(name);
  if (trimmed === "" || Array.from(trimmed).some((c) => c < "\u0020" || c === "/" || c === "\\")) {
    return { ok: false, error: BAD_FILE_NAME };
  }
  return { ok: true, data: trimmed };
}

export type Embed = { start: number; end: number; alt: string; altStart: number; src: string; title: string | null };

export function embedFileId(e: Embed): string | null {
  return attachmentId(e.src);
}

export function embedKind(e: Embed): Kind {
  if (e.title === "video") {
    return "video";
  }
  if (e.title !== null && e.title.startsWith("open:")) {
    return "pdf";
  }
  return "image";
}

export function embedName(e: Embed): string {
  const label = parseEmbedAlt(e.alt).label;
  return label.startsWith(PDF_MARK) ? label.slice(PDF_MARK.length).replace(/^\s+/u, "") : label;
}

export function embedsIn(line: string): Embed[] {
  const found: Embed[] = [];
  let at = 0;
  for (;;) {
    const start = line.indexOf("![", at);
    if (start < 0) {
      break;
    }
    at = start + 2;
    if (start > 0 && line[start - 1] === "\\") {
      continue;
    }
    const close = line.indexOf("]", at);
    if (close < 0) {
      break;
    }
    if (line[close + 1] !== "(") {
      continue;
    }
    const paren = line.indexOf(")", close + 2);
    if (paren < 0) {
      continue;
    }
    const inside = line.slice(close + 2, paren);
    const sp = inside.indexOf(" ");
    let src = inside;
    let title: string | null = null;
    if (sp >= 0) {
      src = inside.slice(0, sp);
      const rest = inside.slice(sp + 1).trim();
      title = rest.length >= 2 && rest.startsWith('"') && rest.endsWith('"') ? rest.slice(1, -1) : null;
    }
    const end = paren + 1;
    found.push({ start, end, alt: line.slice(at, close), altStart: at, src, title });
    at = end;
  }
  return found;
}
