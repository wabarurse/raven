import { groupByDate } from "../../core/dateGroups";
import type { Zone } from "../../core/time";

export type ListMode = "notes" | "hnotes" | "trash";

export type ListSort = "updated" | "created" | "title";

export const SORTS: ListSort[] = ["updated", "created", "title"];

export type Scroll = "center" | "top" | "bottom";

export type ListLine = { t: "group"; label: string; count: number; key: string; folded: boolean } | { t: "row"; row: number };

export const HEADER_ROW = Math.floor(Number.MAX_SAFE_INTEGER / 2);

export type Backlinks = { id: string; title: string; sources: Set<string> };

export class ListState {
  mode: ListMode = "notes";
  sort: ListSort = "updated";
  hnoteSort: ListSort = "updated";
  bookmarksOnly = false;
  rows: number[] = [];
  lines: ListLine[] = [];
  lineOfRow: number[] = [];
  selected = 0;
  offset = 0;
  follow = false;
  filter = "";
  rankedFor: string | null = null;
  hold = false;
  held: string[] | null = null;
  remembered = new Map<ListMode, string>();
  trashed: string[] = [];
  lastClick: [number, number] | null = null;
  backlinks: Backlinks | null = null;
  folded = new Set<string>();

  step(by: number, count: number): void {
    const last = Math.max(0, count - 1);
    this.selected = Math.min(Math.max(this.selected + by, 0), last);
    this.follow = true;
  }

  select(row: number): void {
    this.selected = row;
    this.follow = true;
  }

  lineOf(row: number): number {
    return this.lineOfRow[row] ?? row;
  }

  lineCount(): number {
    return this.lines.length === 0 ? this.rows.length : this.lines.length;
  }

  line(line: number): ListLine | null {
    if (this.lines.length === 0) {
      return line < this.rows.length ? { t: "row", row: line } : null;
    }
    return this.lines[line] ?? null;
  }

  reveal(rows: number): void {
    if (rows === 0) {
      return;
    }
    const count = this.lineCount();
    if (this.follow) {
      this.follow = false;
      const line = this.lineOf(this.selected);
      const above = line > 0 ? this.line(line - 1) : null;
      const top = above !== null && above.t === "group" ? line - 1 : line;
      if (top < this.offset) {
        this.offset = top;
      } else if (line >= this.offset + rows) {
        this.offset = line + 1 - rows;
      }
    }
    this.offset = Math.min(this.offset, Math.max(0, count - rows));
  }

  scrollTo(to: Scroll, rows: number): void {
    this.follow = false;
    const line = this.lineOf(this.selected);
    if (to === "top") {
      this.offset = line;
    } else if (to === "center") {
      this.offset = Math.max(0, line - Math.floor(rows / 2));
    } else {
      this.offset = Math.max(0, line + 1 - rows);
    }
  }
}

export function heldOrder(sorted: string[], held: readonly string[]): string[] {
  const current = new Set(sorted);
  const seen = new Set(held);
  const out = sorted.filter((id) => !seen.has(id));
  for (const id of held) {
    if (current.has(id)) {
      out.push(id);
    }
  }
  return out;
}

export function groupLines(
  order: readonly number[],
  timeOf: (at: number) => string,
  nowMs: number,
  zone: Zone,
  folded: ReadonlySet<string> | null,
): [ListLine[], number[], number[]] {
  const timed = order.map((at): [number, string] => [at, timeOf(at)]);
  const groups = groupByDate(timed, (item) => item[1], nowMs, zone);
  const lines: ListLine[] = [];
  const lineOf: number[] = [];
  const rows: number[] = [];
  groups.forEach((group, index) => {
    const isFolded = folded !== null && folded.has(group.key);
    const count = group.items.length;
    if (isFolded) {
      lineOf.push(lines.length);
      rows.push(HEADER_ROW + index);
    }
    lines.push({ t: "group", label: group.label, count, key: group.key, folded: isFolded });
    if (isFolded) {
      return;
    }
    for (const [at] of group.items) {
      lineOf.push(lines.length);
      lines.push({ t: "row", row: rows.length });
      rows.push(at);
    }
  });
  return [lines, lineOf, rows];
}
