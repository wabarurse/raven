import { strWidth } from "../../core/text";
import { BOLD, style, type Buffer, type Rect } from "../../view/buffer";
import type { Theme } from "../../view/theme";
import { fit } from "../../view/widgets";
import { DIM, DOTS_X, DOTS_Y, dot, glyph, LABEL, LINK, linkAlpha, LIT_LINK, MARK, MARKED, mix, nodeColor, PX_PER_DOT, shapeOf, sizeStep, weight, type Viewport } from "./canvas";
import type { GraphSettings, Model } from "./model";

const LABEL_WIDTH = 28;
const NONE = -1;
const TONE_DIM = 1;
const TONE_NORMAL = 2;
const TONE_LIT = 3;
const BITS = [
  [0x01, 0x02, 0x04, 0x40],
  [0x08, 0x10, 0x20, 0x80],
];

export type Look = { model: Model; xs: Float32Array; ys: Float32Array; view: Viewport; settings: GraphSettings; lit: number | null; allLabels: boolean; matches: boolean[]; theme: Theme };

export type Label = { node: number; column: number; row: number };

export class Canvas {
  area: Rect = { x: 0, y: 0, width: 0, height: 0 };
  private dots = new Uint8Array(0);
  private tone = new Uint8Array(0);
  private hits = new Int32Array(0);
  private occupied = new Uint8Array(0);
  labels: Label[] = [];
  visible = 0;

  clear(area: Rect): void {
    const cells = area.width * area.height;
    this.area = area;
    this.dots = new Uint8Array(cells);
    this.tone = new Uint8Array(cells);
    this.hits = new Int32Array(cells).fill(NONE);
    this.occupied = new Uint8Array(cells);
    this.labels = [];
    this.visible = 0;
  }

  private index(column: number, row: number): number {
    return row * this.area.width + column;
  }

  private line(from: [number, number], to: [number, number], tone: number): void {
    const w = this.area.width * DOTS_X;
    const h = this.area.height * DOTS_Y;
    const dx = to[0] - from[0];
    const dy = to[1] - from[1];
    let t0 = 0;
    let t1 = 1;
    const edges: [number, number][] = [
      [-dx, from[0]],
      [dx, w - 1 - from[0]],
      [-dy, from[1]],
      [dy, h - 1 - from[1]],
    ];
    for (const [p, q] of edges) {
      if (p === 0) {
        if (q < 0) {
          return;
        }
      } else {
        const t = q / p;
        if (p < 0) {
          t0 = Math.max(t0, t);
        } else {
          t1 = Math.min(t1, t);
        }
      }
    }
    if (t0 > t1 || !Number.isFinite(t0) || !Number.isFinite(t1)) {
      return;
    }
    const x0 = from[0] + dx * t0;
    const y0 = from[1] + dy * t0;
    const x1 = from[0] + dx * t1;
    const y1 = from[1] + dy * t1;
    const steps = Math.max(Math.ceil(Math.max(Math.abs(x1 - x0), Math.abs(y1 - y0))), 1);
    const sx = (x1 - x0) / steps;
    const sy = (y1 - y0) / steps;
    const maxX = this.area.width * 2 - 1;
    const maxY = this.area.height * 4 - 1;
    let x = x0;
    let y = y0;
    for (let i = 0; i <= steps; i++) {
      const px = Math.min(Math.trunc(Math.max(x, 0)), maxX);
      const py = Math.min(Math.trunc(Math.max(y, 0)), maxY);
      const cell = Math.floor(py / 4) * this.area.width + Math.floor(px / 2);
      this.dots[cell] = (this.dots[cell] ?? 0) | (BITS[px % 2]?.[py % 4] ?? 0);
      if ((this.tone[cell] ?? 0) < tone) {
        this.tone[cell] = tone;
      }
      x += sx;
      y += sy;
    }
  }

  private cellOf(d: [number, number]): [number, number] | null {
    if (!Number.isFinite(d[0]) || !Number.isFinite(d[1]) || d[0] < 0 || d[1] < 0) {
      return null;
    }
    const column = Math.trunc(d[0] / DOTS_X);
    const row = Math.trunc(d[1] / DOTS_Y);
    return column < this.area.width && row < this.area.height ? [column, row] : null;
  }

  nodeAt(column: number, row: number): number | null {
    const a = this.area;
    if (column < a.x || row < a.y || column >= a.x + a.width || row >= a.y + a.height) {
      return null;
    }
    const c = column - a.x;
    const r = row - a.y;
    for (const dx of [0, -1, 1]) {
      const x = c + dx;
      if (x >= 0 && x < a.width) {
        const hit = this.hits[this.index(x, r)] ?? NONE;
        if (hit !== NONE) {
          return hit;
        }
      }
    }
    return null;
  }

  cellOfNode(node: number): [number, number] | null {
    const at = this.hits.indexOf(node);
    if (at < 0) {
      return null;
    }
    return [this.area.x + (at % this.area.width), this.area.y + Math.floor(at / this.area.width)];
  }

  draw(look: Look, buffer: Buffer, area: Rect): void {
    this.clear(area);
    if (area.width === 0 || area.height === 0) {
      return;
    }
    const { model, xs, ys, view, settings, lit, allLabels, matches, theme } = look;
    const nodes = model.graph.nodes;
    const count = Math.min(nodes.length, xs.length, ys.length);
    const size: [number, number] = [area.width, area.height];
    const at = (node: number): [number, number] => dot(view, size, xs[node] ?? 0, ys[node] ?? 0);
    const neighbors = lit === null ? [] : (model.neighbors[lit] ?? []);
    const matched = (node: number): boolean => matches.length === 0 || matches[node] === true;
    const bright = (node: number): boolean => matched(node) && (lit === null || lit === node || neighbors.includes(node));
    const dimming = lit !== null || matches.length > 0;
    const toneOf = (s: number, t: number): number => (!dimming ? TONE_NORMAL : !(bright(s) && bright(t)) ? TONE_DIM : lit !== null ? TONE_LIT : TONE_NORMAL);
    for (const [s, t] of model.ends) {
      if (s < count && t < count) {
        this.line(at(s), at(t), toneOf(s, t));
      }
    }
    const alpha = linkAlpha(settings);
    const tones = [theme.rgb(mix(LINK, alpha * 0.5)), theme.rgb(mix(LINK, alpha)), theme.rgb(mix(LIT_LINK, Math.max(0.65, alpha)))];
    const bg = theme.bg;
    for (let row = 0; row < area.height; row++) {
      for (let column = 0; column < area.width; column++) {
        const cell = this.index(column, row);
        const d = this.dots[cell] ?? 0;
        if (d === 0) {
          continue;
        }
        const c = buffer.cell(area.x + column, area.y + row);
        if (c !== null) {
          c.setSymbol(String.fromCodePoint(0x2800 + d)).setStyle(style({ fg: tones[Math.max(1, this.tone[cell] ?? 1) - 1] ?? tones[0], bg }));
        }
      }
    }
    if (settings.arrows) {
      this.arrows(look, buffer, area, at, toneOf, tones, alpha);
    }
    const order = [...model.order].reverse().filter((n) => n !== lit);
    if (lit !== null) {
      order.push(lit);
    }
    for (const node of order) {
      if (node >= count) {
        continue;
      }
      const cell = this.cellOf(at(node));
      const record = nodes[node];
      if (cell === null || record === undefined) {
        continue;
      }
      this.visible += 1;
      const marked = lit === node;
      const base = marked ? MARKED : nodeColor(record, settings);
      const color = bright(node) ? base : mix(base, DIM);
      const [g, bold] = marked ? [MARK, true] : glyph(shapeOf(record, settings), sizeStep(weight(record, settings)));
      const c = buffer.cell(area.x + cell[0], area.y + cell[1]);
      if (c !== null) {
        c.setSymbol(g).setStyle(style({ fg: theme.rgb(color), bg, add: bold || marked ? BOLD : 0 }));
      }
      const i = this.index(cell[0], cell[1]);
      this.hits[i] = node;
      this.occupied[i] = 1;
    }
    this.drawLabels(look, buffer, area, at, bright, count);
  }

  private arrows(look: Look, buffer: Buffer, area: Rect, at: (n: number) => [number, number], toneOf: (s: number, t: number) => number, tones: number[], alpha: number): void {
    const { model, theme } = look;
    const count = Math.min(model.graph.nodes.length, look.xs.length, look.ys.length);
    model.graph.links.forEach((link, i) => {
      const ends = model.ends[i];
      if (ends === undefined) {
        return;
      }
      const [s, t] = ends;
      if (!link.directed || s >= count || t >= count || s === t) {
        return;
      }
      const from = at(s);
      const to = at(t);
      const dx = to[0] - from[0];
      const dy = to[1] - from[1];
      if (Math.hypot(dx, dy) < 3 * DOTS_Y) {
        return;
      }
      const flat = Math.abs(dx) >= Math.abs(dy);
      const head: [number, number] = flat ? [to[0] - Math.sign(dx) * 1.5 * DOTS_X, to[1] - (dy / Math.abs(dx)) * 1.5 * DOTS_X] : [to[0] - (dx / Math.abs(dy)) * DOTS_Y, to[1] - Math.sign(dy) * DOTS_Y];
      const cell = this.cellOf(head);
      if (cell === null) {
        return;
      }
      const g = flat ? (dx >= 0 ? "\u25b8" : "\u25c2") : dy >= 0 ? "\u25be" : "\u25b4";
      const tone = toneOf(s, t);
      const color = tone === TONE_LIT ? theme.rgb(LIT_LINK) : tone === TONE_DIM ? (tones[0] ?? 0) : theme.rgb(mix(LINK, Math.min(alpha * 1.8, 1)));
      const c = buffer.cell(area.x + cell[0], area.y + cell[1]);
      if (c !== null) {
        c.setSymbol(g).setStyle(style({ fg: color, bg: theme.bg }));
      }
    });
  }

  private drawLabels(look: Look, buffer: Buffer, area: Rect, at: (n: number) => [number, number], bright: (n: number) => boolean, count: number): void {
    const { model, view, settings, lit, allLabels, theme } = look;
    const nodes = model.graph.nodes;
    const labels = settings.labels;
    if (labels <= 0 || view.zoom * PX_PER_DOT < 0.25 / labels) {
      return;
    }
    const first = lit !== null && lit < count ? lit : null;
    const all = first === null ? [...model.order] : [first, ...model.order.filter((n) => n !== first)];
    for (const node of all) {
      const record = nodes[node];
      if (node >= count || record === undefined || (!allLabels && record.degree <= 1)) {
        continue;
      }
      const cell = this.cellOf(at(node));
      if (cell === null || this.hits[this.index(cell[0], cell[1])] !== node) {
        continue;
      }
      const [column, row] = cell;
      const text = fit(record.label, LABEL_WIDTH);
      const width = strWidth(text);
      if (width === 0) {
        continue;
      }
      const half = Math.floor(width / 2);
      const places: [number, number][] = [
        [column + 2, row],
        [column - half, row + 1],
        [column - 1 - width, row],
        [column - half, row - 1],
      ];
      const free = ([x, y]: [number, number]): boolean => {
        if (x < 0 || y < 0 || x + width > area.width || y >= area.height) {
          return false;
        }
        for (let cx = x - 1; cx <= x + width; cx++) {
          if (cx >= 0 && cx < area.width && this.occupied[this.index(cx, y)] === 1) {
            return false;
          }
        }
        return true;
      };
      const place = places.find(free);
      if (place === undefined) {
        continue;
      }
      const [x, y] = place;
      const color = bright(node) ? LABEL : mix(LABEL, DIM + 0.1);
      const s = style({ fg: theme.rgb(color), bg: theme.bg });
      buffer.setString(area.x + x, area.y + y, text, s);
      for (const beside of [x - 1, x + width]) {
        if (beside >= 0 && beside < area.width && this.occupied[this.index(beside, y)] !== 1) {
          const c = buffer.cell(area.x + beside, area.y + y);
          if (c !== null) {
            c.setSymbol(" ").setStyle(s);
          }
        }
      }
      for (let cx = x; cx < x + width; cx++) {
        this.occupied[this.index(cx, y)] = 1;
      }
      this.labels.push({ node, column: area.x + x, row: area.y + y });
    }
  }
}
