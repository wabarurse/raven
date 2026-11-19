import type { App } from "../app";
import type { Command } from "../event";
import { openFile } from "../attach/viewer";
import { open as openHnote } from "../hnotes/flow";
import { commitFilter, setFilter, setMode } from "../screens/list";
import { back, top } from "../shell/pages";
import * as toast from "../shell/toast";
import { DOTS_X, DOTS_Y, dot } from "./canvas";
import { CANNOT_OPEN, canvasSize } from "./flow";

export function focusNode(app: App, node: number): void {
  const record = app.graph.model.graph.nodes[node];
  if (record === undefined) {
    return;
  }
  app.graph.focused = record.id;
  app.graph.hovered = null;
  const size = canvasSize(app);
  const s = app.graph;
  const x = s.xs[node];
  const y = s.ys[node];
  if (size === null || x === undefined || y === undefined) {
    return;
  }
  const [dx, dy] = dot(s.view, size, x, y);
  if (!(dx >= 0 && dx < size[0] * DOTS_X) || !(dy >= 0 && dy < size[1] * DOTS_Y)) {
    s.view.x = x;
    s.view.y = y;
    s.follow = false;
  }
}

export function focusStep(app: App, by: number): void {
  const s = app.graph;
  const order = s.model.order.filter((n) => s.matches.length === 0 || s.matches[n] === true);
  if (order.length === 0) {
    return;
  }
  const current = s.focusedNode();
  const at = current === null ? -1 : order.indexOf(current);
  const len = order.length;
  const next = at >= 0 ? (((at + by) % len) + len) % len : by >= 0 ? 0 : len - 1;
  focusNode(app, order[next] ?? 0);
}

export function focusToward(app: App, dx: number, dy: number): void {
  const s = app.graph;
  const count = Math.min(s.model.graph.nodes.length, s.xs.length);
  const cur = s.focusedNode();
  const current = cur !== null && cur < count ? cur : null;
  const x = current === null ? s.view.x : (s.xs[current] ?? 0);
  const y = current === null ? s.view.y : (s.ys[current] ?? 0);
  let best: [number, number] | null = null;
  for (let node = 0; node < count; node++) {
    if (node === current) {
      continue;
    }
    const ox = (s.xs[node] ?? 0) - x;
    const oy = (s.ys[node] ?? 0) - y;
    const along = ox * dx + oy * dy;
    const across = Math.abs(ox * dy - oy * dx);
    if (along > 0 && across <= along) {
      const score = along + 2 * across;
      if (best === null || score < best[1]) {
        best = [node, score];
      }
    }
  }
  if (best !== null) {
    focusNode(app, best[0]);
  } else if (current === null) {
    focusStep(app, 1);
  }
}

export function unfocus(app: App): void {
  app.graph.focused = null;
}

export function openNode(app: App, node: number): Command[] {
  const record = app.graph.model.graph.nodes[node];
  if (record === undefined) {
    return [];
  }
  const colon = record.id.indexOf(":");
  const kind = colon < 0 ? record.id : record.id.slice(0, colon);
  const target = colon < 0 ? "" : record.id.slice(colon + 1);
  if (kind === "note") {
    return app.openNote(target);
  }
  if (kind === "tag") {
    const commands: Command[] = [];
    for (let i = 0; i < 16 && top(app).t !== "list"; i++) {
      commands.push(...back(app));
    }
    if (app.list.mode !== "notes") {
      setMode(app, "notes");
    }
    commands.push(...setFilter(app, `tag:${target}`));
    commitFilter(app);
    return commands;
  }
  if (kind === "missing") {
    toast.info(app, `\u201c${record.label}\u201d does not exist yet (the graph is view only)`);
    return [];
  }
  if (kind === "hnote") {
    return openHnote(app, target);
  }
  if (kind === "file" && app.attach.file(target) !== null) {
    return openFile(app, target);
  }
  toast.info(app, CANNOT_OPEN);
  return [];
}

export function openFocused(app: App): Command[] {
  const node = app.graph.focusedNode() ?? app.graph.lit();
  return node === null ? [] : openNode(app, node);
}
