import { viewRowLead, viewRowVirtual, type ViewRow } from "../../core/editor/core";
import { glyph } from "../../core/icons";
import { charWidth, strWidth } from "../../core/text";
import { refineNeedsCheck, refineSummary } from "../../../../shared/notesEngine/src/refine";
import { addMod, bg, BOLD, fg, rgbOf, right, style, type Buffer, type Color, type Rect } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import type { Theme } from "../../view/theme";
import { fit } from "../../view/widgets";
import type { App } from "../app";
import type { Command } from "../event";
import { dismissOpen, revertOpen } from "../refine/flow";
import { SHIMMER_STEP_MS, SHIMMER_SWEEP_MS } from "../refine/state";
import { EXPORT_PROMPT } from "./ids";
import type { Open } from "./open";

export function mark(): string {
  return glyph("refine");
}
export const QUEUED = "waiting for another refine to finish…";
export const REFINED = "refined";
export const EXPORT_LABEL = "export pdf to: ";
export const EXPORT_HINT = "enter save · esc cancel";
export const EXPORT_REPLACE_LABEL = "exists — enter replaces: ";
export const EXPORTING = "exporting pdf…";
const WARNING: [number, number, number] = [0xfb, 0xbf, 0x24];

export type Act = "revert" | "dismiss";

export type Bar = { text: string; warning: boolean; error: boolean; usage: string | null; buttons: [string, Act][] };

export function bar(app: App, open: Open): Bar | null {
  const job = app.refine.manager.job(open.id);
  if (job === null) {
    return null;
  }
  const name = app.refine.manager.name();
  const working = (text: string): Bar => ({ text, warning: false, error: false, usage: null, buttons: [["cancel esc", "dismiss"]] });
  const s = job.state;
  switch (s.phase) {
    case "queued":
      return working(QUEUED);
    case "loading":
      return working(s.text);
    case "refining":
    case "review":
      return working(`refining with ${name}…`);
    case "applied": {
      const check = refineNeedsCheck(s.report);
      const usage = app.refine.usage(open.id);
      return {
        text: check ? `${REFINED} · ${refineSummary(s.report)}` : REFINED,
        warning: check,
        error: false,
        usage: usage === null ? null : usage.line(),
        buttons: [
          ["u revert", "revert"],
          ["esc close", "dismiss"],
        ],
      };
    }
    case "error":
      return { text: s.message, warning: true, error: true, usage: null, buttons: [["close esc", "dismiss"]] };
  }
}

export function wanted(app: App, open: Open): boolean {
  const ex = app.export;
  return (ex.prompt !== null && ex.prompt.noteId === open.id) || ex.exporting === open.id || app.refine.manager.job(open.id) !== null;
}

export function layout(row: Rect, b: Bar): [number, [Act, number, number][]] {
  const inner = Math.max(0, row.width - 4);
  const cells = (buttons: [string, Act][]): number => Math.max(0, buttons.reduce((n, [label]) => n + strWidth(label) + 3, 0) - 1);
  let shown = b.buttons;
  const text = strWidth(b.text);
  while (shown.length > 0 && (cells(shown) + 2 + 8 > inner || (text <= inner && text + 2 + cells(shown) > inner))) {
    shown = shown.slice(1);
  }
  const room = shown.length === 0 ? inner : inner - cells(shown) - 2;
  let x = row.x + 3 + Math.min(text, room) + 2;
  const placed: [Act, number, number][] = [];
  for (const [label, act] of shown) {
    const width = strWidth(label) + 2;
    placed.push([act, x, width]);
    x += width + 1;
  }
  return [room, placed];
}

function renderPrompt(app: App, frame: Frame, row: Rect): boolean {
  const theme = app.theme;
  const open = app.note;
  const prompt = app.export.prompt;
  if (open === null || prompt === null || prompt.noteId !== open.id) {
    return false;
  }
  const base = style({ fg: theme.text, bg: theme.panel });
  const quiet = fg(base, theme.muted);
  const width = row.width;
  const replacing = prompt.exists === prompt.path.trim();
  const label = replacing ? EXPORT_REPLACE_LABEL : EXPORT_LABEL;
  const hintCells = strWidth(EXPORT_HINT) + 2;
  const showHint = width > strWidth(label) + strWidth(prompt.path) + hintCells + 3;
  const field = Math.max(0, width - (strWidth(label) + 2 + (showHint ? hintCells : 0)));
  const fieldX = row.x + 1 + strWidth(label);
  const buffer = frame.buffer;
  buffer.setStringn(row.x + 1, row.y, label, width - 1, replacing ? fg(base, theme.rgb(WARNING)) : quiet);
  const cs = [...prompt.path];
  let from = cs.length;
  let cellsUsed = 0;
  while (from > 0) {
    const w = charWidth(cs[from - 1] ?? "");
    if (cellsUsed + w + 1 > field) {
      break;
    }
    cellsUsed += w;
    from -= 1;
  }
  buffer.setStringn(fieldX, row.y, cs.slice(from).join(""), field, prompt.selected ? bg(base, theme.selection) : base);
  if (showHint) {
    buffer.setStringn(right(row) - hintCells, row.y, EXPORT_HINT, hintCells, quiet);
  }
  if (app.focus === EXPORT_PROMPT) {
    frame.setCursor(fieldX + cellsUsed, row.y);
  }
  return true;
}

export function render(app: App, frame: Frame, row: Rect): void {
  const theme = app.theme;
  const base = style({ fg: theme.text, bg: theme.panel });
  const quiet = fg(base, theme.muted);
  const open = app.note;
  if (open === null) {
    return;
  }
  const width = row.width;
  frame.buffer.setStyle(row, base);
  if (row.width < 8 || renderPrompt(app, frame, row)) {
    return;
  }
  if (app.export.exporting === open.id) {
    frame.buffer.setStringn(row.x + 1, row.y, EXPORTING, width - 1, quiet);
    return;
  }
  const b = bar(app, open);
  if (b === null) {
    return;
  }
  const [room, placed] = layout(row, b);
  const buffer = frame.buffer;
  buffer.setStringn(row.x + 1, row.y, mark(), 1, fg(base, theme.accent));
  const s = b.error ? fg(base, theme.danger) : b.warning ? fg(base, theme.rgb(WARNING)) : b.text.startsWith(REFINED) ? addMod(base, BOLD) : base;
  buffer.setStringn(row.x + 3, row.y, fit(b.text, room), room, s);
  const shown = b.buttons.slice(b.buttons.length - placed.length);
  shown.forEach(([label], i) => {
    const p = placed[i];
    if (p === undefined) {
      return;
    }
    const [, x, cells] = p;
    const hs = bg(base, theme.hover);
    buffer.setStyle({ x, y: row.y, width: cells, height: 1 }, hs);
    buffer.setStringn(x + 1, row.y, label, cells - 2, hs);
  });
  if (b.usage !== null) {
    const usage = b.usage;
    const lastPlaced = placed[placed.length - 1];
    const from = (lastPlaced === undefined ? row.x + 3 + Math.min(strWidth(b.text), room) : lastPlaced[1] + lastPlaced[2]) + 2;
    const left = Math.max(0, right(row) - (from + 1));
    const sep = usage.indexOf(" · ");
    const tokens = sep === -1 ? usage : usage.slice(sep + 3);
    const lastSep = usage.lastIndexOf(" · ");
    const tail = lastSep === -1 ? null : usage.slice(lastSep + 3);
    const cost = tail !== null && tail.startsWith("$") ? tail : tokens;
    const fits = [usage, tokens, cost].find((t) => strWidth(t) <= left);
    if (fits !== undefined) {
      buffer.setStringn(from, row.y, fits, left, quiet);
    }
  }
}

export function click(app: App, column: number, row: Rect): Command[] {
  const open = app.note;
  if (open === null) {
    return [];
  }
  if (app.export.prompt !== null && app.export.prompt.noteId === open.id) {
    app.setFocus(EXPORT_PROMPT);
    return [];
  }
  const b = bar(app, open);
  if (b === null) {
    return [];
  }
  const hit = layout(row, b)[1].find(([, x, width]) => column >= x && column < x + width);
  if (hit === undefined) {
    return [];
  }
  return hit[0] === "revert" ? revertOpen(app) : dismissOpen(app);
}

export function mix(from: [number, number, number], to: [number, number, number], share: number): [number, number, number] {
  const channel = (a: number, b: number): number => Math.round(a + (b - a) * share);
  return [channel(from[0], to[0]), channel(from[1], to[1]), channel(from[2], to[2])];
}

function rgbOfColor(c: Color, fallback: [number, number, number]): [number, number, number] {
  return c >= 0 ? rgbOf(c) : fallback;
}

export function shimmer(buffer: Buffer, text: Rect, y: number, row: ViewRow, now: number, theme: Theme): void {
  const from = Math.min(viewRowLead(row), text.width);
  const to = Math.min(row.layout.rowWidth(row.row), text.width);
  if (to <= from || viewRowVirtual(row)) {
    return;
  }
  const hover = rgbOfColor(theme.hover, [0x33, 0x33, 0x33]);
  const accent = rgbOfColor(theme.accent, [0xa8, 0x8b, 0xfa]);
  const peak = mix(accent, hover, 0.55);
  const width = Math.max(text.width, 1);
  const band = Math.max(width * 0.3, 4);
  const step = Math.floor((now % SHIMMER_SWEEP_MS) / SHIMMER_STEP_MS);
  const steps = SHIMMER_SWEEP_MS / SHIMMER_STEP_MS;
  const centre = (step / steps) * (width + 2 * band) - band;
  for (let x = from; x < to; x++) {
    const near = Math.max(1 - Math.abs(x - centre) / band, 0);
    const cell = buffer.cell(text.x + x, y);
    if (cell !== null) {
      cell.bg = theme.rgb(mix(hover, peak, near));
      cell.fg = theme.muted;
    }
  }
}
