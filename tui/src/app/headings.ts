import { viewRowSegs, type ViewRow } from "../core/editor/core";
import type { Seg } from "../core/editor/layout";
import { graphemes } from "../core/graphemes";
import { strWidth } from "../core/text";
import { addMod, BOLD, bottom, fg, UNDERLINED, type Buffer, type Rect, type Style } from "../view/buffer";
import type { Theme } from "../view/theme";
import type { App } from "./app";

export const SIZED = [3, 2, 1, 1, 1, 1];
export const UNSIZED = [1, 1, 1, 1, 1, 1];

export function scales(app: App): number[] {
  return app.attach.textSizing ? SIZED : UNSIZED;
}

export function afterUpdate(app: App): void {
  const s = scales(app);
  if (app.note !== null) {
    app.note.editor.setHeadingScales(s);
  }
}

export function headingStyle(level: number, base: Style, theme: Theme): Style {
  const bold = addMod(base, BOLD);
  if (level === 1) {
    return addMod(fg(bold, theme.headings[0] ?? theme.accent), UNDERLINED);
  }
  if (level === 2) {
    return fg(bold, theme.headings[1] ?? theme.accent);
  }
  if (level === 3) {
    return fg(bold, theme.headings[2] ?? theme.accent);
  }
  return fg(bold, theme.muted);
}

export function multicell(scale: number, text: string): string {
  return `\x1b]66;s=${scale};${text}\x07`;
}

export function paintSized(buffer: Buffer, text: Rect, y: number, row: ViewRow, styleOf: (seg: Seg) => Style): boolean {
  const scale = row.layout.scale;
  if (scale < 2 || y + scale > bottom(text)) {
    return false;
  }
  for (const seg of viewRowSegs(row)) {
    const s = styleOf(seg);
    let x = seg.x;
    for (const g of graphemes(seg.text)) {
      const cells = Math.max(1, strWidth(g)) * scale;
      if (x + cells > text.width) {
        return true;
      }
      const shown = g === "\t" ? " " : g;
      for (let dy = 0; dy < scale; dy++) {
        for (let dx = 0; dx < cells; dx++) {
          const cell = buffer.cell(text.x + x + dx, y + dy);
          if (cell === null) {
            continue;
          }
          cell.reset();
          cell.setStyle(s);
          if (dx === 0 && dy === 0) {
            cell.setSymbol(multicell(scale, shown));
            cell.forcedWidth = 1;
          } else {
            cell.skip = true;
          }
        }
      }
      x += cells;
    }
  }
  return true;
}
