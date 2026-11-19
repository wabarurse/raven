import { plural } from "../../core/dateGroups";
import { strWidth } from "../../core/text";
import { addMod, BOLD, fg, style, type Rect } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import { block, fit } from "../../view/widgets";
import type { App } from "../app";
import type { Command, MouseEvent } from "../event";
import { BACK } from "../screens/rows";
import { GRAPH } from "../screens/ids";
import { back, viewerOpen } from "../shell/pages";
import { wrapped } from "../attach/embed";
import { DOTS_X, DOTS_Y, MARK, fitView } from "./canvas";
import { areas, DOUBLE_CLICK_MS, NO_LINKS, wheel } from "./flow";
import { focusNode, openNode, unfocus } from "./focus";
import type { Counts } from "./state";

export const TITLE = "graph";
export const MODE = "VIEW";
export const PARTIAL = "some online items are unavailable. local note links remain available.";

export function grouped(n: number): string {
  const digits = String(n);
  let out = "";
  [...digits].forEach((d, at) => {
    if (at > 0 && (digits.length - at) % 3 === 0) {
      out += " ";
    }
    out += d;
  });
  return out;
}

function counted(count: number, noun: string): string {
  const words = plural(count, noun);
  const sp = words.indexOf(" ");
  return `${grouped(count)} ${sp < 0 ? noun : words.slice(sp + 1)}`;
}

export function countsText(c: Counts, room: number): string {
  const items = [counted(c.notes, "note")];
  for (const [n, noun] of [[c.hnotes, "hnote"], [c.files, "file"], [c.tags, "tag"]] satisfies [number, string][]) {
    if (n > 0) {
      items.push(counted(n, noun));
    }
  }
  items.push(counted(c.links, "link"));
  for (let shown = items.length; ; shown--) {
    const text = items.slice(0, shown).join(" \u00b7 ");
    if (strWidth(text) <= room || shown <= 1) {
      return fit(text, room);
    }
  }
}

export function statusLeft(app: App): string {
  const s = app.graph;
  let out = MODE;
  const lit = s.lit();
  const node = lit === null ? undefined : s.model.graph.nodes[lit];
  if (node !== undefined) {
    out += `  ${MARK} ${node.label} \u00b7 ${node.missing ? "not created yet" : plural(node.degree, "link")}`;
  }
  const filter = s.filter.trim();
  if (filter !== "" && app.shell.row.input === null) {
    out += `  /${filter} (${String(s.matching())} match)`;
  }
  return out;
}

export function hints(app: App): string[] {
  return app.size[0] >= 100 ? ["hjkl pan", "+/- zoom", "0 centre", "Tab next", "\u23ce open", "/ filter", "q back"] : ["hjkl", "+/-", "Tab", "\u23ce open", "q"];
}

export function render(app: App, frame: Frame, area: Rect): void {
  const parts = areas(area);
  const size: [number, number] = [parts.canvas.width, parts.canvas.height];
  const s = app.graph;
  const before = s.canvas.area;
  if ((before.width !== size[0] || before.height !== size[1]) && s.follow && s.xs.length > 0 && size[0] > 0 && size[1] > 0) {
    s.view = fitView(s.xs, s.ys, size);
  }
  const theme = app.theme;
  const base = style({ fg: theme.text, bg: theme.bg });
  const muted = fg(base, theme.muted);
  const buffer = frame.buffer;
  block(buffer, area, base);
  if (parts.header.height > 0 && area.width >= 12) {
    buffer.setString(area.x + 1, parts.header.y, BACK, fg(base, theme.accent));
    const titleX = area.x + 1 + strWidth(BACK) + 2;
    const around = s.local === null ? null : (app.notes.find((n) => n.id === s.local)?.title ?? null);
    const title = around === null ? TITLE : `${TITLE} · ${around}`;
    buffer.setString(titleX, parts.header.y, title, addMod(base, BOLD));
    const used = titleX - area.x + strWidth(title) + 3;
    const room = Math.max(0, area.width - (used + 1));
    if (s.built && room >= 8) {
      const counts = countsText(s.counts, room);
      buffer.setString(area.x + area.width - 1 - strWidth(counts), parts.header.y, counts, muted);
    }
  }
  if (parts.rule.height > 0) {
    buffer.setString(area.x, parts.rule.y, "\u2500".repeat(area.width), fg(base, theme.border));
  }
  const c = parts.canvas;
  if (c.width === 0 || c.height === 0 || s.model.graph.nodes.length === 0) {
    s.canvas.clear(c);
    if (c.width > 0 && c.height > 0 && s.built) {
      const room = Math.max(1, c.width - 4);
      const lines = wrapped(NO_LINKS, room).map(([, l]) => l);
      const rows = Math.min(Math.max(lines.length, 1), c.height);
      const y = c.y + Math.floor((c.height - rows) / 2);
      const x = c.x + Math.min(2, Math.max(0, c.width - room));
      lines.slice(0, rows).forEach((line, i) => {
        const w = strWidth(line);
        buffer.setStyle({ x, y: y + i, width: room, height: 1 }, muted);
        buffer.setStringn(x + Math.floor((room - Math.min(w, room)) / 2), y + i, line, room, muted);
      });
    }
  } else {
    s.canvas.draw({ model: s.model, xs: s.xs, ys: s.ys, view: s.view, settings: s.settings, lit: s.lit(), allLabels: s.allLabels, matches: s.matches, theme }, buffer, c);
  }
  const partial = s.settings.scope === "all" && (app.links.allError || app.hnotes.error !== null);
  if (partial && c.height > 1 && c.width > 4) {
    buffer.setString(c.x + 1, c.y, fit(PARTIAL, c.width - 2), fg(base, theme.highlight));
  }
}

export function hover(app: App, event: MouseEvent): boolean {
  if (!app.graph.shown || app.shell.popup !== null || viewerOpen(app)) {
    return false;
  }
  const node = app.graph.canvas.nodeAt(event.column, event.row);
  const record = node === null ? undefined : app.graph.model.graph.nodes[node];
  const id = record === undefined ? null : record.id;
  if (id === app.graph.hovered) {
    return false;
  }
  app.graph.hovered = id;
  return true;
}

function inside(r: Rect, x: number, y: number): boolean {
  return x >= r.x && y >= r.y && x < r.x + r.width && y < r.y + r.height;
}

export function mouse(app: App, event: MouseEvent, area: Rect): Command[] {
  const parts = areas(area);
  const k = event.kind;
  const s = app.graph;
  if (k.t === "down" && k.button === "left") {
    app.setFocus(GRAPH);
    if (inside(parts.header, event.column, event.row)) {
      const column = Math.max(0, event.column - area.x);
      return column >= 1 && column < 1 + strWidth(BACK) ? back(app) : [];
    }
    if (inside(parts.canvas, event.column, event.row)) {
      s.drag = { from: [event.column, event.row], origin: { ...s.view }, node: s.canvas.nodeAt(event.column, event.row) };
    }
    return [];
  }
  if (k.t === "drag" && k.button === "left") {
    const d = s.drag;
    if (d !== null) {
      s.view.x = d.origin.x - ((event.column - d.from[0]) * DOTS_X) / d.origin.zoom;
      s.view.y = d.origin.y - ((event.row - d.from[1]) * DOTS_Y) / d.origin.zoom;
      s.follow = false;
    }
    return [];
  }
  if (k.t === "up" && k.button === "left") {
    const d = s.drag;
    s.drag = null;
    if (d === null || d.from[0] !== event.column || d.from[1] !== event.row) {
      return [];
    }
    if (d.node === null) {
      s.lastClick = null;
      unfocus(app);
      return [];
    }
    const node = d.node;
    const last = s.lastClick;
    const double = last !== null && last[0] === node && Math.max(0, app.now - last[1]) <= DOUBLE_CLICK_MS;
    focusNode(app, node);
    if (double) {
      s.lastClick = null;
      return openNode(app, node);
    }
    s.lastClick = [node, app.now];
    return [];
  }
  if ((k.t === "scrollUp" || k.t === "scrollDown") && inside(parts.canvas, event.column, event.row)) {
    wheel(app, event.column, event.row, k.t === "scrollUp");
  }
  return [];
}
