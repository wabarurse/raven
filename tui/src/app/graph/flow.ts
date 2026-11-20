import { stableFileUrl } from "../../core/attachments";
import type { Rect } from "../../view/buffer";
import type { Settings } from "../../store/settings";
import type { App } from "../app";
import type { Command } from "../event";
import { ensureAll } from "../links";
import { ensureList } from "../hnotes/flow";
import { GRAPH } from "../screens/ids";
import { regions } from "../shell/layout";
import { back, push, top } from "../shell/pages";
import { DOTS_X, DOTS_Y, fitView, zoomAt } from "./canvas";
import { hnoteLabel } from "../../net/remote";
import type { Extra, GraphEvent, GraphNode, Model } from "./model";
import { position } from "./model";
import { localOf, settingsOf, type Counts, type GraphState } from "./state";

export const NO_LINKS = "no linked items yet. link items to see them in the graph.";
export const CANNOT_OPEN = "this item cannot be opened in this build yet.";
const PAN_COLUMNS = 4;
const PAN_ROWS = 2;
export const FAST = 4;
const ZOOM_KEY = 1.25;
const ZOOM_WHEEL = 1.15;
export const DOUBLE_CLICK_MS = 400;

export function configure(app: App, graph: Settings["graph"]): void {
  const [settings, allLabels] = settingsOf(graph);
  app.graph.base = settings;
  app.graph.allLabels = allLabels;
  apply(app, false);
}

function apply(app: App, relayout: boolean): void {
  const s = app.graph;
  const settings = localOf(s.base, s.local);
  if (JSON.stringify(s.settings) !== JSON.stringify(settings)) {
    s.settings = settings;
    s.dirty = true;
    if (relayout) {
      s.reset = true;
      s.fitPending = true;
    }
  }
}

export function isShown(app: App): boolean {
  return top(app).t === "graph";
}

export function open(app: App): Command[] {
  app.graph.local = null;
  apply(app, true);
  push(app, { t: "graph" });
  return [];
}

export function openLocal(app: App, noteId: string): Command[] {
  app.graph.local = noteId;
  app.graph.focused = null;
  apply(app, true);
  push(app, { t: "graph" });
  return [];
}

export function escape(app: App): Command[] {
  if (app.graph.focused !== null) {
    app.graph.focused = null;
    return [];
  }
  return back(app);
}

function insertBeforeQuit(commands: Command[], extra: Command[]): void {
  if (extra.length > 0) {
    const at = commands.findIndex((c) => c.t === "quit");
    commands.splice(at < 0 ? commands.length : at, 0, ...extra);
  }
}

export function afterUpdate(app: App, commands: Command[]): void {
  const extra: Command[] = [];
  const s = app.graph;
  const shown = isShown(app) && !app.quitting;
  if (shown !== s.shown) {
    s.shown = shown;
    if (!shown) {
      s.drag = null;
      s.hovered = null;
    }
  }
  if (shown) {
    const current = app.loaded && app.index.notes === app.notes;
    const stale = s.dirty || s.reset || !s.live || s.sent !== app.index;
    if (current && stale) {
      s.generation += 1;
      s.sent = app.index;
      s.live = true;
      s.dirty = false;
      const reset = s.reset;
      s.reset = false;
      extra.push({ t: "graph", request: { t: "load", generation: s.generation, index: app.index, settings: { ...s.settings }, reset, extra: extraInputs(app) } });
    }
  } else if (s.live) {
    s.live = false;
    extra.push({ t: "graph", request: { t: "pause" } });
  }
  insertBeforeQuit(commands, extra);
  if (shown && s.settings.scope === "all") {
    const wanted = ensureAll(app);
    if (app.hnotes.error === null) {
      wanted.push(...ensureList(app));
    }
    insertBeforeQuit(commands, wanted);
  }
  if (app.attach.files !== s.seenFiles) {
    s.seenFiles = app.attach.files;
    s.dirty = true;
  }
}

function count(model: Model): Counts {
  const c: Counts = { notes: 0, hnotes: 0, files: 0, tags: 0, links: model.graph.links.length };
  for (const n of model.graph.nodes) {
    if (n.missing) {
      continue;
    }
    if (n.type === "note") {
      c.notes += 1;
    } else if (n.type === "hnote") {
      c.hnotes += 1;
    } else if (n.type === "file") {
      c.files += 1;
    } else if (n.type === "tag") {
      c.tags += 1;
    }
  }
  return c;
}

export function onEvent(app: App, event: GraphEvent): boolean {
  const s = app.graph;
  const shown = s.shown;
  if (event.generation !== s.generation) {
    return false;
  }
  s.xs = event.xs;
  s.ys = event.ys;
  s.settling = !event.settled;
  if (event.t === "built") {
    s.model = event.model;
    s.built = true;
    s.lastClick = null;
    if (s.focused !== null && position(s.model, s.focused) === null) {
      s.focused = null;
    }
    if (s.hovered !== null && position(s.model, s.hovered) === null) {
      s.hovered = null;
    }
    s.counts = count(s.model);
    rematch(s);
    if (event.changed) {
      s.fitPending = true;
      s.follow = true;
    }
    if (event.settled && s.fitPending) {
      fit(app);
    }
  } else if (s.fitPending || (s.follow && s.drag === null)) {
    fit(app);
  }
  return shown;
}

export function nodeMatches(node: GraphNode, query: string): boolean {
  if (query.startsWith("tag:")) {
    const tag = query.slice(4).trim().replace(/^#+/u, "");
    if (tag === "") {
      return true;
    }
    const isTag = node.type === "tag" && node.id.startsWith("tag:") && node.id.slice(4).toLowerCase() === tag;
    return isTag || (node.tags ?? []).some((t) => t.toLowerCase() === tag);
  }
  return node.label.toLowerCase().includes(query);
}

function rematch(s: GraphState): void {
  const query = s.filter.trim().toLowerCase();
  s.matches = query === "" ? [] : s.model.graph.nodes.map((n) => nodeMatches(n, query));
}

export function setFilter(app: App, text: string): Command[] {
  if (app.graph.filter !== text) {
    app.graph.filter = text;
    rematch(app.graph);
  }
  return [];
}

export function recenter(app: App): void {
  const s = app.graph;
  s.reset = true;
  s.fitPending = true;
  s.follow = true;
  fit(app);
}

export type Areas = { header: Rect; rule: Rect; canvas: Rect };

export function areas(area: Rect): Areas {
  const header: Rect = { ...area, height: Math.min(area.height, 1) };
  const ruleRows = area.height >= 4 ? 1 : 0;
  const rule: Rect = { ...area, y: area.y + header.height, height: ruleRows };
  const used = header.height + ruleRows;
  return { header, rule, canvas: { ...area, y: area.y + used, height: area.height - used } };
}

export function screenArea(app: App): Rect | null {
  const found = regions(app.layout()).find(([id]) => id === GRAPH);
  return found === undefined ? null : found[1];
}

export function canvasSize(app: App): [number, number] | null {
  const area = screenArea(app);
  if (area === null) {
    return null;
  }
  const c = areas(area).canvas;
  return c.width > 0 && c.height > 0 ? [c.width, c.height] : null;
}

export function fit(app: App): void {
  const size = canvasSize(app);
  const s = app.graph;
  if (size === null || s.xs.length === 0) {
    return;
  }
  s.view = fitView(s.xs, s.ys, size);
  s.fitPending = false;
}

export function pan(app: App, columns: number, rows: number): void {
  const s = app.graph;
  s.view.x += (columns * PAN_COLUMNS * DOTS_X) / s.view.zoom;
  s.view.y += (rows * PAN_ROWS * DOTS_Y) / s.view.zoom;
  s.follow = false;
  s.fitPending = false;
}

export function zoom(app: App, steps: number): void {
  const size = canvasSize(app);
  if (size === null) {
    return;
  }
  zoomAt(app.graph.view, size, Math.floor(size[0] / 2), Math.floor(size[1] / 2), ZOOM_KEY ** steps);
  app.graph.follow = false;
  app.graph.fitPending = false;
}

export function wheel(app: App, column: number, row: number, up: boolean): void {
  const area = screenArea(app);
  if (area === null) {
    return;
  }
  const c = areas(area).canvas;
  if (c.width === 0 || c.height === 0) {
    return;
  }
  zoomAt(app.graph.view, [c.width, c.height], Math.min(Math.max(0, column - c.x), c.width - 1), Math.min(Math.max(0, row - c.y), c.height - 1), up ? ZOOM_WHEEL : 1 / ZOOM_WHEEL);
  app.graph.follow = false;
  app.graph.fitPending = false;
}

export function extraInputs(app: App): Extra {
  const server = app.sync.server;
  const files: [string, string, string][] = app.attach.files.map((f) => [f.id, f.name, stableFileUrl(server, f.id)]);
  if (app.graph.settings.scope !== "all") {
    return { files, hnotes: [], links: [] };
  }
  const hnotes: [string, string][] = app.hnotes.listed().map((h) => [h.id, hnoteLabel(h)]);
  const links = (app.links.all ?? []).map((l) => ({ entityAType: l.entityAType, entityAId: l.entityAId, entityBType: l.entityBType, entityBId: l.entityBId }));
  return { files, hnotes, links };
}
