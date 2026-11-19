import type { Theme } from "../../view/theme";
import type { GraphNode, GraphSettings } from "./model";

export const DOTS_X = 2;
export const DOTS_Y = 4;
export const PX_PER_DOT = 4;
export const MAX_FIT_ZOOM = Math.fround(2.5 / PX_PER_DOT);
export const MIN_ZOOM = Math.fround(0.004);
export const MAX_ZOOM = 8;
export const MARK = "\u25c9";
export const DIM = 0.2;
const BACKGROUND: Rgb = [0x1e, 0x1e, 0x1e];
export const LINK: Rgb = [150, 150, 150];
export const LIT_LINK: Rgb = [168, 139, 250];
export const LABEL: Rgb = [0xbc, 0xbc, 0xbc];
export const MARKED: Rgb = [0xa8, 0x8b, 0xfa];
export const NEW_GROUP_COLOR = "#a78bfa";
export const PALETTE = ["#a78bfa", "#6ea8fe", "#f7a072", "#7dd3a8", "#f2c94c", "#ef6f6c", "#5ad1e6", "#b3b3b3"];

export type Rgb = [number, number, number];

export type NodeShape = "circle" | "square" | "diamond" | "triangle";

export type NodeSymbol = { color: string; shape: NodeShape };

export const NODE_SYMBOLS: Record<string, NodeSymbol> = { note: { color: "#6ea8fe", shape: "circle" }, hnote: { color: "#f7a072", shape: "diamond" } };

export const DEFAULT_SYMBOL: NodeSymbol = { color: "#9aa0a6", shape: "circle" };

export function symbolFor(type: string): NodeSymbol {
  return NODE_SYMBOLS[type] ?? DEFAULT_SYMBOL;
}

export type Viewport = { x: number; y: number; zoom: number };

export function defaultViewport(): Viewport {
  return { x: 0, y: 0, zoom: MAX_FIT_ZOOM };
}

export function dot(v: Viewport, size: [number, number], x: number, y: number): [number, number] {
  const w = size[0] * DOTS_X;
  const h = size[1] * DOTS_Y;
  return [(x - v.x) * v.zoom + w / 2, (y - v.y) * v.zoom + h / 2];
}

export function world(v: Viewport, size: [number, number], column: number, row: number): [number, number] {
  const w = size[0] * DOTS_X;
  const h = size[1] * DOTS_Y;
  return [((column + 0.5) * DOTS_X - w / 2) / v.zoom + v.x, ((row + 0.5) * DOTS_Y - h / 2) / v.zoom + v.y];
}

function range(values: ArrayLike<number>): [number, number] | null {
  let out: [number, number] | null = null;
  for (let i = 0; i < values.length; i++) {
    const v = values[i] ?? NaN;
    if (Number.isFinite(v)) {
      out = out === null ? [v, v] : [Math.min(out[0], v), Math.max(out[1], v)];
    }
  }
  return out;
}

export function fitView(xs: ArrayLike<number>, ys: ArrayLike<number>, size: [number, number]): Viewport {
  const rx = range(xs);
  const ry = range(ys);
  if (rx === null || ry === null) {
    return defaultViewport();
  }
  const w = Math.max(Math.max(0, size[0] - 14) * DOTS_X, DOTS_X);
  const h = Math.max(Math.max(0, size[1] - 2) * DOTS_Y, DOTS_Y);
  const zoom = Math.min(Math.max(Math.min(w / Math.max(rx[1] - rx[0], 1e-3), h / Math.max(ry[1] - ry[0], 1e-3)), MIN_ZOOM), MAX_FIT_ZOOM);
  return { x: (rx[0] + rx[1]) / 2 + ((5 * DOTS_X) / zoom) * (size[0] >= 40 ? 1 : 0), y: (ry[0] + ry[1]) / 2, zoom };
}

export function zoomAt(v: Viewport, size: [number, number], column: number, row: number, factor: number): void {
  const before = world(v, size, column, row);
  v.zoom = Math.min(Math.max(v.zoom * factor, MIN_ZOOM), MAX_ZOOM);
  const after = world(v, size, column, row);
  v.x += before[0] - after[0];
  v.y += before[1] - after[1];
}

export function mix(color: Rgb, alphaIn: number): Rgb {
  const alpha = Math.min(Math.max(alphaIn, 0), 1);
  const channel = (c: number, b: number): number => Math.round(b + (c - b) * alpha);
  return [channel(color[0], BACKGROUND[0]), channel(color[1], BACKGROUND[1]), channel(color[2], BACKGROUND[2])];
}

export function hex(color: string): Rgb | null {
  const m = /^#([0-9a-fA-F]{2})([0-9a-fA-F]{2})([0-9a-fA-F]{2})$/u.exec(color);
  if (m === null) {
    return null;
  }
  return [parseInt(m[1] ?? "0", 16), parseInt(m[2] ?? "0", 16), parseInt(m[3] ?? "0", 16)];
}

export function nodeColor(node: GraphNode, settings: GraphSettings): Rgb {
  const own = node.color === null ? null : hex(node.color);
  if (own !== null) {
    return own;
  }
  if (settings.scope === "notes") {
    if (node.type === "tag") {
      return [0xa8, 0x8b, 0xfa];
    }
    return node.missing ? [0x66, 0x66, 0x66] : [0xb3, 0xb3, 0xb3];
  }
  return hex(symbolFor(node.type).color) ?? [0x9a, 0xa0, 0xa6];
}

export function weight(node: GraphNode, settings: GraphSettings): number {
  return Math.sqrt(Math.max(1, node.val)) * settings.nodeSize;
}

export function sizeStep(w: number): number {
  return w < 1.5 ? 0 : w < 2.5 ? 1 : 2;
}

export function glyph(shape: NodeShape, step: number): [string, boolean] {
  const pairs: Record<NodeShape, [string, string]> = { circle: ["\u2022", "\u25cf"], diamond: ["\u2666", "\u25c6"], triangle: ["\u25b4", "\u25b2"], square: ["\u25aa", "\u25a0"] };
  const [small, big] = pairs[shape];
  return step === 0 ? [small, false] : step === 1 ? [big, false] : [big, true];
}

export function shapeOf(node: GraphNode, settings: GraphSettings): NodeShape {
  return settings.scope === "notes" ? "circle" : symbolFor(node.type).shape;
}

export function linkAlpha(settings: GraphSettings): number {
  return Math.min(Math.max((0.44 * settings.linkWidth) / 1.5, 0.12), 1);
}

export function swatch(theme: Theme, color: string): number {
  return theme.rgb(hex(color) ?? LABEL);
}
