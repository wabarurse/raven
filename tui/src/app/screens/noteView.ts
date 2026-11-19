import { EditorCore, viewRowEmbed, viewRowLead, viewRowSegs, viewRowVirtual, type ViewRow } from "../../core/editor/core";
import { F, type Face } from "../../core/editor/inline";
import { strWidth } from "../../core/text";
import { addMod, bg, BOLD, bottom, CROSSED_OUT, fg, ITALIC, removeMod, style, UNDERLINED, type Buffer, type Rect, type Style } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import type { Theme } from "../../view/theme";
import { block, centeredLine, fit } from "../../view/widgets";
import type { App } from "../app";
import { headingStyle, paintSized } from "../headings";
import { litLines } from "../refine/flow";
import { render as renderCompletion } from "./completeView";
import { NOTE } from "./ids";
import { areas, chrome, NO_FILE } from "./noteLayout";
import { render as renderStrip, shimmer } from "./strip";
import { render as renderTitle } from "./title";

function has(face: Face, bits: number): boolean {
  return (face.bits & bits) !== 0;
}

export function faceStyle(face: Face, theme: Theme): Style {
  let s = style({ fg: theme.text, bg: theme.bg });
  if (face.heading > 0) {
    s = headingStyle(face.heading, s, theme);
  }
  if (has(face, F.QUOTE)) {
    s = fg(s, theme.muted);
  }
  if (has(face, F.CODE)) {
    s = bg(fg(s, theme.code), theme.panel);
  }
  if (has(face, F.MATH)) {
    s = addMod(fg(s, theme.code), ITALIC);
  }
  if (face.color !== null) {
    s = fg(s, theme.rgb([face.color[0], face.color[1], face.color[2]]));
  }
  if (has(face, F.BOLD)) {
    s = addMod(s, BOLD);
  }
  if (has(face, F.ITALIC)) {
    s = addMod(s, ITALIC);
  }
  if (has(face, F.STRIKE)) {
    s = addMod(s, CROSSED_OUT);
  }
  if (has(face, F.HIGHLIGHT)) {
    s = bg(s, theme.highlight);
  }
  if (has(face, F.LINK)) {
    s = addMod(fg(s, theme.accent), UNDERLINED);
  }
  if (has(face, F.MISSING)) {
    s = fg(s, theme.muted);
  }
  if (has(face, F.BADGE)) {
    s = removeMod(addMod(s, BOLD), UNDERLINED);
  }
  if (has(face, F.TAG)) {
    s = bg(fg(s, theme.rgb([0x58, 0xa8, 0xb8])), theme.rgb([0x1a, 0x30, 0x38]));
  }
  if (has(face, F.FOOTNOTE)) {
    s = addMod(fg(s, theme.rgb([0x98, 0x88, 0xc8])), BOLD);
  }
  if (has(face, F.CALLOUT)) {
    s = addMod(s, BOLD);
  }
  if (has(face, F.DONE)) {
    s = addMod(fg(s, theme.muted), CROSSED_OUT);
  }
  if (has(face, F.LIST_MARK | F.RULE)) {
    s = fg(s, theme.muted);
  }
  if (has(face, F.CHECKBOX)) {
    s = removeMod(fg(s, theme.accent), CROSSED_OUT);
  }
  if (has(face, F.COMMENT)) {
    s = addMod(fg(s, theme.muted), ITALIC);
  }
  if (has(face, F.MARK)) {
    s = removeMod(fg(s, theme.muted), UNDERLINED | CROSSED_OUT);
  }
  return s;
}

export function gutterX(area: Rect, text: Rect): number | null {
  return text.x >= area.x + 2 ? text.x - 2 : null;
}

function numberGutter(area: Rect, text: Rect): [number, number] | null {
  const room = Math.max(0, text.x - area.x - 3);
  if (room < 2) {
    return null;
  }
  const width = Math.min(room, 5);
  return [text.x - 3 - width, width];
}

function paintRow(buffer: Buffer, text: Rect, y: number, row: ViewRow, theme: Theme): void {
  const width = text.width;
  const line = { ...text, y, height: 1 };
  const quiet = style({ fg: theme.muted, bg: theme.bg });
  if (viewRowEmbed(row) !== null) {
    return;
  }
  const virt = viewRowVirtual(row);
  if (row.layout.table !== null) {
    buffer.setStringn(text.x, y, row.layout.rowText(row.row), width, style({ fg: theme.border, bg: theme.bg }));
  } else if (virt && row.layout.rows[row.row]?.rule === true) {
    buffer.setStringn(text.x, y, "─".repeat(width), width, style({ fg: theme.border, bg: theme.bg }));
    return;
  }
  const isBlock = virt && row.layout.table === null;
  if (virt && !isBlock) {
    return;
  }
  const fill = isBlock ? "none" : row.layout.fill;
  if (fill === "code") {
    buffer.setStyle(line, style({ fg: theme.code, bg: theme.panel }));
  } else if (fill === "rule") {
    buffer.setStringn(text.x, y, "─".repeat(width), width, quiet);
  }
  if (viewRowLead(row) > 0 && !isBlock) {
    buffer.setStringn(text.x, y, row.layout.leadText, width, quiet);
  }
  const sized = fill !== "rule" && !isBlock && paintSized(buffer, text, y, row, (seg) => faceStyle(seg.face, theme));
  if (fill !== "rule" && !sized) {
    for (const seg of viewRowSegs(row)) {
      if (seg.x >= width) {
        break;
      }
      buffer.setStringn(text.x + seg.x, y, seg.text, width - seg.x, faceStyle(seg.face, theme));
    }
  }
  const badge = row.layout.badge;
  if (badge !== null && row.row === 0) {
    const label = fit(badge, 16);
    const cells = strWidth(label);
    if (row.layout.rowWidth(0) + cells + 3 <= width) {
      buffer.setStringn(text.x + (width - cells - 1), y, label, cells, style({ fg: theme.muted, bg: theme.panel }));
    }
  }
  if (row.folded) {
    const x = EditorCore.placeholderX(row.layout);
    if (x < text.width) {
      buffer.setStringn(text.x + x, y, "…", 1, style({ fg: theme.muted, bg: theme.panel }));
    }
  }
  const tint = (cells: [number, number], color: number): void => {
    const from = Math.min(cells[0], text.width);
    const to = Math.min(cells[1], text.width);
    buffer.setStyle({ x: text.x + from, y, width: Math.max(0, to - from), height: 1 }, style({ bg: color }));
  };
  for (const cells of row.matches) {
    tint(cells, theme.find);
  }
  if (row.selected !== null) {
    tint(row.selected, theme.selection);
  }
}

export function render(app: App, frame: Frame, area: Rect): void {
  const theme = app.theme;
  const base = style({ fg: theme.text, bg: theme.bg });
  block(frame.buffer, area, base);
  const focused = app.focus === NOTE;
  const { title, text, strip } = areas(area, chrome(app));
  const lit = litLines(app);
  const now = app.now;
  const open = app.note;
  if (open === null) {
    if (area.height > 0) {
      centeredLine(frame.buffer, { ...area, y: area.y + Math.floor(area.height / 2), height: 1 }, NO_FILE, fg(base, theme.muted));
    }
    return;
  }
  const at = app.vim.engine.cursorOffset(open.editor);
  const cursorLine = open.editor.rope().charToLine(Math.min(at, open.editor.lenChars()));
  const numbers = app.vim.numbers;
  const relative = app.vim.relative;
  if (text.width >= 2 && text.height > 0) {
    open.editor.setViewport(text.width, text.height);
    const view = open.editor.view();
    const buffer = frame.buffer;
    view.rows.forEach((row, i) => {
      const y = text.y + i;
      paintRow(buffer, text, y, row, theme);
      const gx = gutterX(area, text);
      if (row.fold !== null && gx !== null) {
        buffer.setStringn(gx, y, row.fold ? "▸" : "▾", 1, style({ fg: theme.muted, bg: theme.bg }));
      }
      const ng = numberGutter(area, text);
      if (numbers && row.row === 0 && !viewRowVirtual(row) && ng !== null) {
        const [x, width] = ng;
        const shown = relative && row.line !== cursorLine ? Math.abs(row.line - cursorLine) : row.line + 1;
        const label = String(shown).padStart(width, " ");
        const s = row.line === cursorLine ? style({ fg: theme.text }) : style({ fg: theme.muted });
        buffer.setStringn(x, y, label, width, bg(s, theme.bg));
      }
      if (lit !== null && row.line >= lit[0] && row.line <= lit[1]) {
        shimmer(buffer, text, y, row, now, theme);
      }
    });
    app.paintEmbeds(open, view, buffer, text);
    if (focused && view.cursor !== null) {
      const cx = text.x + view.cursor[0];
      const cy = text.y + view.cursor[1];
      frame.setCursor(cx, cy);
      renderCompletion(app, frame, text, [cx, cy]);
    }
  }
  renderTitle(app, frame, title);
  if (strip !== null) {
    renderStrip(app, frame, strip);
  }
}

export { bottom };
