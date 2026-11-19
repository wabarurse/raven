import { attachmentKind } from "../attachments";
import { parseEmbedAlt } from "../../../../shared/notesEngine/src/embedSize";
import { embeddedContent, type NoteIndex } from "../knowledge";
import { findMarkdownTables } from "../tables";
import { DOCUMENT_HEAD, DOCUMENT_STYLE, DOCUMENT_TAIL } from "./document";

function escapeHtml(s: string): string {
  return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
}

function renderMath(latex: string, display = false): string {
  const marker = display ? "$$" : "$";
  return `<code>${escapeHtml(marker + latex + marker)}</code>`;
}

function renderEmphasis(segment: string): string {
  let s = escapeHtml(segment);
  s = s.replace(/!\[([^\]]*)\]\(([^)\s]+)(?:\s+&quot;(.*?)&quot;)?\)/g, (_m: string, alt: string, url: string, titleIn: string | undefined) => {
    const { label, width, height } = parseEmbedAlt(alt);
    let title = titleIn;
    if (title === "video" || attachmentKind("", label) === "video" || attachmentKind("", url) === "video") {
      return `<a href="${url}">${label} \u00b7 Open original video</a>`;
    }
    const opens = title !== undefined && title.startsWith("open:");
    if (opens || /\.pdf(?:#|$)/i.test(label) || /\.pdf(?:#|$)/i.test(url)) {
      title = title !== undefined && opens ? title : `open:${url}`;
      const target = title.slice("open:".length);
      return `<span data-pdf="${target}"${width !== null && width !== 0 ? ` data-width="${String(width)}"` : ""}><a href="${target}">${label}</a></span>`;
    }
    const size = (width !== null && width !== 0 ? ` width="${String(width)}"` : "") + (height !== null && height !== 0 ? ` height="${String(height)}"` : "");
    return `<img alt="${label}" src="${url}"${size} />`;
  });
  s = s.replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_m: string, label: string, url: string) => `<a href="${url}">${label}</a>`);
  s = s.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
  s = s.replace(/~~([^~]+)~~/g, "<del>$1</del>");
  s = s.replace(/==([^=]+)==/g, "<mark>$1</mark>");
  s = s.replace(/\[\[([^\]|]+)(?:\|([^\]]+))?\]\]/g, (_m: string, target: string, alias: string | undefined) => `<span class="note-reference">${alias ?? target}</span>`);
  s = s.replace(/\[\^([\w-]+)\]/g, '<sup><a href="#fn-$1">$1</a></sup>');
  s = s.replace(/\*([^*\n]+)\*/g, "<em>$1</em>");
  s = s.replace(/(^|[^\w])_([^_\n]+)_(?=[^\w]|$)/g, "$1<em>$2</em>");
  return s;
}

function renderInline(text: string): string {
  return text
    .split(/(`[^`]+`|\$[^$\n]+\$)/g)
    .map((part) => {
      const code = /^`([^`]+)`$/.exec(part);
      const math = /^\$([^$]+)\$$/.exec(part);
      if (code !== null) {
        return `<code>${escapeHtml(code[1] ?? "")}</code>`;
      }
      return math !== null ? renderMath(math[1] ?? "") : renderEmphasis(part);
    })
    .join("");
}

function renderLines(lines: string[]): string {
  return lines.map((line) => renderInline(line)).join("<br />");
}

const at = (lines: string[], i: number): string => lines[i] ?? "";

export function markdownToHtml(md: string, index: NoteIndex, sourceId = "", trail: string[] = []): string {
  const cleaned = md.replace(/(`{3,}[^\n]*\n[\s\S]*?\n`{3,}|~{3,}[^\n]*\n[\s\S]*?\n~{3,}|`+[^`]*`+|%%[\s\S]*?(?:%%|$))/g, (part) => (part.startsWith("%%") ? "" : part));
  const lines = cleaned.replace(/\r\n/g, "\n").split("\n");
  const out: string[] = [];
  let paragraph: string[] = [];
  let i = 0;
  const flushParagraph = (): void => {
    if (paragraph.length > 0) {
      out.push(`<p>${renderLines(paragraph)}</p>`);
      paragraph = [];
    }
  };
  while (i < lines.length) {
    const line = at(lines, i);
    if (/^```/.test(line)) {
      flushParagraph();
      const code: string[] = [];
      i++;
      while (i < lines.length && !/^```/.test(at(lines, i))) {
        code.push(at(lines, i));
        i++;
      }
      i++;
      out.push(`<pre><code>${escapeHtml(code.join("\n"))}</code></pre>`);
      continue;
    }
    const embed = /^!\[\[([^\]]+)\]\]$/.exec(line.trim());
    if (embed !== null && index.len() > 0) {
      flushParagraph();
      const result = embeddedContent(index, sourceId, embed[1] ?? "");
      const note = result.note;
      if (note === null || trail.includes(note.id) || trail.length >= 4) {
        out.push(`<p>${escapeHtml(note !== null ? `Circular note embed: ${note.title}` : result.content)}</p>`);
      } else {
        out.push(`<section class="note-embed"><strong>${escapeHtml(note.title)}</strong>${markdownToHtml(result.content, index, note.id, [...trail, note.id])}</section>`);
      }
      i++;
      continue;
    }
    if (/^>\s*\[!([\w-]+)\]/.test(line)) {
      flushParagraph();
      const match = /^>\s*\[!([\w-]+)\][+-]?\s*(.*)$/.exec(line);
      const quote: string[] = [];
      i++;
      while (i < lines.length && /^>/.test(at(lines, i))) {
        quote.push(at(lines, i).replace(/^>\s?/, ""));
        i++;
      }
      const named = match === null ? "" : (match[2] ?? "") !== "" ? (match[2] ?? "") : (match[1] ?? "");
      out.push(`<aside class="callout"><strong>${escapeHtml(named)}</strong>${markdownToHtml(quote.join("\n"), index, sourceId, trail)}</aside>`);
      continue;
    }
    if (line.trim() === "$$") {
      flushParagraph();
      const math: string[] = [];
      i++;
      while (i < lines.length && at(lines, i).trim() !== "$$") {
        math.push(at(lines, i));
        i++;
      }
      i++;
      out.push(renderMath(math.join("\n"), true));
      continue;
    }
    const footnote = /^\[\^([\w-]+)\]:\s*(.*)$/.exec(line);
    if (footnote !== null) {
      flushParagraph();
      const name = footnote[1] ?? "";
      out.push(`<p class="footnote" id="fn-${escapeHtml(name)}"><sup>${escapeHtml(name)}</sup> ${renderInline(footnote[2] ?? "")}</p>`);
      i++;
      continue;
    }
    const tableText = lines.slice(i).join("\n");
    const table = findMarkdownTables(tableText).find((t) => t.from === 0);
    if (table !== undefined) {
      flushParagraph();
      const rows = table.rows.map((row, r) => `<tr>${row.map((cell, c) => {
        const tag = r > 0 ? "td" : "th";
        return `<${tag} style="text-align:${table.align[c] ?? "left"}">${renderInline(cell)}</${tag}>`;
      }).join("")}</tr>`);
      out.push(`<table>${rows.join("")}</table>`);
      i += tableText.slice(0, table.to).split("\n").length;
      continue;
    }
    i = blockRest(lines, i, line, out, flushParagraph, (p) => paragraph.push(p));
  }
  flushParagraph();
  return out.join("\n");
}

function blockRest(lines: string[], start: number, line: string, out: string[], flush: () => void, push: (p: string) => void): number {
  let i = start;
  if (line.trim() === "") {
    flush();
    return i + 1;
  }
  const heading = /^(#{1,6})\s+(.*)$/.exec(line);
  if (heading !== null) {
    flush();
    const level = (heading[1] ?? "#").length;
    out.push(`<h${String(level)}>${renderInline((heading[2] ?? "").trim())}</h${String(level)}>`);
    return i + 1;
  }
  if (/^\s*([-*_])(\s*\1){2,}\s*$/.test(line)) {
    flush();
    out.push("<hr />");
    return i + 1;
  }
  if (/^>\s?/.test(line)) {
    flush();
    const quote: string[] = [];
    while (i < lines.length && /^>\s?/.test(at(lines, i))) {
      quote.push(at(lines, i).replace(/^>\s?/, ""));
      i++;
    }
    out.push(`<blockquote>${renderLines(quote)}</blockquote>`);
    return i;
  }
  if (/^\s*[-*+]\s+/.test(line)) {
    flush();
    const items: string[] = [];
    while (i < lines.length && /^\s*[-*+]\s+/.test(at(lines, i))) {
      const body = at(lines, i).replace(/^\s*[-*+]\s+/, "");
      const task = /^\[([ xX])\]\s+(.*)$/.exec(body);
      if (task !== null) {
        const checked = (task[1] ?? "").toLowerCase() === "x" ? " checked" : "";
        items.push(`<li class="task"><input type="checkbox" disabled${checked} /> ${renderInline(task[2] ?? "")}</li>`);
      } else {
        items.push(`<li>${renderInline(body)}</li>`);
      }
      i++;
    }
    out.push(`<ul>${items.join("")}</ul>`);
    return i;
  }
  if (/^\s*\d+\.\s+/.test(line)) {
    flush();
    const items: string[] = [];
    while (i < lines.length && /^\s*\d+\.\s+/.test(at(lines, i))) {
      items.push(`<li>${renderInline(at(lines, i).replace(/^\s*\d+\.\s+/, ""))}</li>`);
      i++;
    }
    out.push(`<ol>${items.join("")}</ol>`);
    return i;
  }
  push(line.trim());
  return i + 1;
}

export function buildNoteHtml(id: string, title: string, content: string, index: NoteIndex): string {
  return DOCUMENT_HEAD + escapeHtml(title) + DOCUMENT_STYLE + markdownToHtml(content, index, id, [id]) + DOCUMENT_TAIL;
}
