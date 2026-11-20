import { isJsSpace, jsTrim, jsTrimStart, strWidth } from "./text";

export type Align = "left" | "center" | "right";

export function alignSeparator(a: Align): string {
  return a === "left" ? "---" : a === "center" ? ":---:" : "---:";
}

export type MarkdownTable = { from: number; to: number; rows: string[][]; align: Align[] };

export function tableWidth(t: MarkdownTable): number {
  let w = 0;
  for (const r of t.rows) {
    w = Math.max(w, r.length);
  }
  return Math.max(w, t.align.length);
}

export function squared(t: MarkdownTable): MarkdownTable {
  const width = tableWidth(t);
  const rows = t.rows.map((row) => Array.from({ length: width }, (_, i) => row[i] ?? ""));
  const align = Array.from({ length: width }, (_, i): Align => t.align[i] ?? "left");
  return { from: t.from, to: t.to, rows, align };
}

export type Span = { start: number; end: number };

export function cellRanges(text: string): Span[] {
  const lead = text.length - jsTrimStart(text).length;
  const trimmed = jsTrim(text);
  let start = lead;
  let end = start + trimmed.length;
  if (text.slice(start, end).startsWith("|")) {
    start += 1;
  }
  if (end > start && text.slice(start, end).endsWith("|") && !text.slice(start, end - 1).endsWith("\\")) {
    end -= 1;
  }
  const value = text.slice(start, end);
  const cells: Span[] = [];
  let cellStart = 0;
  let code = false;
  let brackets = 0;
  for (let at = 0; at < value.length; at++) {
    const c = value[at];
    if (c === "\\" && at + 1 < value.length) {
      const code2 = value.codePointAt(at + 1) ?? 0;
      at += code2 > 0xffff ? 2 : 1;
      continue;
    }
    if (c === "`") {
      code = !code;
    }
    if (!code && value.startsWith("[[", at)) {
      brackets += 1;
    }
    if (!code && value.startsWith("]]", at)) {
      brackets = Math.max(0, brackets - 1);
    }
    if (c === "|" && !code && brackets === 0) {
      cells.push({ start: cellStart, end: at });
      cellStart = at + 1;
    }
  }
  cells.push({ start: cellStart, end: value.length });
  return cells.map((cell) => {
    const raw = value.slice(cell.start, cell.end);
    const inner = jsTrim(raw);
    if (inner === "") {
      const first = raw[0];
      const gap = first !== undefined && isJsSpace(first) ? first.length : 0;
      const at = start + cell.start + gap;
      return { start: at, end: at };
    }
    const from = start + cell.start + (raw.length - jsTrimStart(raw).length);
    return { start: from, end: from + inner.length };
  });
}

export function splitTableRow(text: string): string[] {
  return cellRanges(text).map((r) => text.slice(r.start, r.end));
}

function isSeparatorCell(cell: string): boolean {
  let dashes = cell.startsWith(":") ? cell.slice(1) : cell;
  dashes = dashes.endsWith(":") ? dashes.slice(0, -1) : dashes;
  return dashes.length >= 3 && /^-+$/.test(dashes);
}

export function separatorRow(text: string): Align[] | null {
  const align: Align[] = [];
  for (const r of cellRanges(text)) {
    const cell = text.slice(r.start, r.end);
    if (!isSeparatorCell(cell)) {
      return null;
    }
    const s = cell.startsWith(":");
    const e = cell.endsWith(":");
    align.push(s && e ? "center" : e ? "right" : "left");
  }
  return align;
}

function fenceMarker(line: string): string | null {
  const rest = jsTrimStart(line);
  const first = rest[0];
  if (first !== "`" && first !== "~") {
    return null;
  }
  let len = 0;
  while (rest[len] === first) {
    len++;
  }
  return len >= 3 ? rest.slice(0, len) : null;
}

export function isBodyRow(line: string): boolean {
  return jsTrim(line) !== "" && line.includes("|");
}

export function findMarkdownTables(text: string): MarkdownTable[] {
  const lines = text.split("\n");
  const tables: MarkdownTable[] = [];
  let offset = 0;
  let fenced = false;
  let i = 0;
  while (i < lines.length) {
    const line = lines[i] ?? "";
    if (fenceMarker(line) !== null) {
      fenced = !fenced;
      offset += line.length + 1;
      i += 1;
      continue;
    }
    const next = lines[i + 1];
    const align = next === undefined ? null : separatorRow(next);
    if (align !== null && next !== undefined && !fenced && line.includes("|")) {
      const from = offset;
      const rows = [splitTableRow(line)];
      offset += line.length + next.length + 2;
      i += 2;
      while (i < lines.length && isBodyRow(lines[i] ?? "")) {
        const body = lines[i] ?? "";
        rows.push(splitTableRow(body));
        offset += body.length + 1;
        i += 1;
      }
      tables.push({ from, to: Math.min(text.length, offset - 1), rows, align });
    } else {
      offset += line.length + 1;
      i += 1;
    }
  }
  return tables;
}

function cellText(cell: string): string {
  return cell.replaceAll("\r\n", "<br>").replaceAll("\n", "<br>");
}

export function serializeTable(table: MarkdownTable): string {
  const width = tableWidth(table);
  const row = (cells: string[]): string => `| ${cells.join(" | ")} |`;
  const header = table.rows[0] ?? [];
  const lines: string[] = [];
  lines.push(row(Array.from({ length: width }, (_, i) => cellText(header[i] ?? ""))));
  lines.push(row(Array.from({ length: width }, (_, i) => alignSeparator(table.align[i] ?? "left"))));
  for (const cells of table.rows.slice(1)) {
    lines.push(row(Array.from({ length: width }, (_, i) => cellText(cells[i] ?? ""))));
  }
  return lines.join("\n");
}

export function alignedTable(input: MarkdownTable): string {
  const table = squared(input);
  const width = tableWidth(table);
  const widths = Array.from({ length: width }, (_, i) => {
    let w = 0;
    for (const row of table.rows) {
      w = Math.max(w, strWidth(cellText(row[i] ?? "")));
    }
    return Math.max(w, 3);
  });
  const pad = (cell: string, w: number, align: Align): string => {
    const c = cellText(cell);
    const room = Math.max(0, w - strWidth(c));
    if (align === "right") {
      return " ".repeat(room) + c;
    }
    if (align === "center") {
      return " ".repeat(Math.floor(room / 2)) + c + " ".repeat(room - Math.floor(room / 2));
    }
    return c + " ".repeat(room);
  };
  const row = (cells: string[]): string =>
    `| ${Array.from({ length: width }, (_, i) => pad(cells[i] ?? "", widths[i] ?? 3, table.align[i] ?? "left")).join(" | ")} |`;
  const lines: string[] = [];
  const header = table.rows[0];
  if (header !== undefined) {
    lines.push(row(header));
  }
  const rule = Array.from({ length: width }, (_, i) => {
    const w = widths[i] ?? 3;
    const a = table.align[i] ?? "left";
    if (a === "left") {
      return "-".repeat(w);
    }
    if (a === "center") {
      return `:${"-".repeat(w - 2)}:`;
    }
    return `${"-".repeat(w - 1)}:`;
  });
  lines.push(`| ${rule.join(" | ")} |`);
  for (const cells of table.rows.slice(1)) {
    lines.push(row(cells));
  }
  return lines.join("\n");
}

export function escapePipes(text: string): string {
  let out = "";
  let previous = "";
  for (const c of text) {
    if (c === "|" && previous !== "\\") {
      out += "\\";
    }
    out += c;
    previous = c;
  }
  return out;
}
