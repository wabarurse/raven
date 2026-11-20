import { expect, test } from "bun:test";
import { AUTOSAVE_MS } from "../../src/app/app";
import { fitView, type Viewport } from "../../src/app/graph/canvas";
import { position } from "../../src/app/graph/model";
import { CANNOT_OPEN, DOUBLE_CLICK_MS, NO_LINKS } from "../../src/app/graph/flow";
import { GRAPH, LIST, NOTE } from "../../src/app/screens/ids";
import { advance, chord, click, drag, draw, event, ex, key, mouse, open, pages, paste, resize, screen, settle, typeText, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { showGraph, cellText, graphCell, graphLabels, graphNode, graphNodes, graphPosition, lastToast, set } from "../kit/graph";

const NOTES: [string, string][] = [
  ["Hub", "[[North]] [[East]] [[South]] [[West]]"],
  ["North", "[[Hub]] #topic"],
  ["East", "[[Hub]] [[Far]]"],
  ["South", "[[Hub]] #topic"],
  ["West", "[[Hub]] [[Nowhere]]"],
  ["Far", "[[East]]"],
  ["Alone", "nothing here"],
];

function graph(): Harness {
  const h = Harness.withNotes(120, 40, NOTES);
  set(h, "graph.tags", "true");
  set(h, "graph.orphans", "true");
  ex(h, "settings");
  showGraph(h);
  expect(h.app.focus).toBe(GRAPH);
  return h;
}

const loads = (h: Harness): number => h.graphSent.filter((r) => r.t === "load").length;

function fitted(h: Harness): Viewport {
  draw(h);
  const g = h.app.graph;
  return fitView(g.xs, g.ys, [g.canvas.area.width, g.canvas.area.height]);
}

const sorted = (xs: string[]): string[] => [...xs].sort();

test("the graph page shows what settings.toml asks for and counts it", () => {
  const h = graph();
  expect(pages(h)).toEqual(["list", "graph"]);
  expect(sorted(graphNodes(h))).toEqual(["#topic", "Alone", "East", "Far", "Hub", "North", "Nowhere", "South", "West"]);
  const s = screen(h);
  const header = s.split("\n")[0] ?? "";
  expect(header.startsWith(" \u2039 notes  graph")).toBe(true);
  expect(header.trimEnd().endsWith("7 notes \u00b7 1 tag \u00b7 13 links")).toBe(true);
  expect((s.split("\n")[1] ?? "").startsWith("\u2500\u2500\u2500\u2500")).toBe(true);
  expect(s).toContain("VIEW");
  expect(s.includes("hjkl pan") && s.includes("q back")).toBe(true);
  expect([...s].some((c) => c >= "\u2801" && c <= "\u28ff")).toBe(true);
  expect(sorted(graphLabels(h))).toEqual(["#topic", "East", "Far", "Hub", "North", "South", "West"]);
  expect(h.app.graph.view).toEqual(fitted(h));
  set(h, "graph.orphans", "false");
  set(h, "graph.tags", "false");
  set(h, "graph.labels", "2");
  ex(h, "settings");
  expect(sorted(graphNodes(h))).toEqual(["East", "Far", "Hub", "North", "Nowhere", "South", "West"]);
  expect(screen(h)).toContain("6 notes \u00b7 11 links");
  expect(sorted(graphLabels(h))).toEqual(["East", "Far", "Hub", "North", "Nowhere", "South", "West"]);
  set(h, "graph.labels", "0");
  ex(h, "settings");
  expect(graphLabels(h)).toEqual([]);
  const again = h.relaunch();
  showGraph(again);
  expect(graphNodes(again)).not.toContain("Alone");
  expect(again.app.graph.settings.tags).toBe(false);
});

test("hjkl and arrows pan, shifted letters pan faster, plus and minus zoom and zero recentres", () => {
  const h = graph();
  const start = { ...h.app.graph.view };
  const v = (): Viewport => h.app.graph.view;
  key(h, "right");
  expect(v().x > start.x && v().y === start.y).toBe(true);
  key(h, "h");
  expect(Math.abs(v().x - start.x)).toBeLessThan(1e-3);
  key(h, "down");
  expect(v().y).toBeGreaterThan(start.y);
  for (const k of ["k", "l", "left", "j", "up"]) {
    key(h, k);
  }
  expect(Math.abs(v().x - start.x) < 1e-3 && Math.abs(v().y - start.y) < 1e-3).toBe(true);
  const before = { ...v() };
  chord(h, "L", { shift: true });
  const fast = v().x - before.x;
  key(h, "h");
  chord(h, "H", { shift: true });
  const slow = before.x - v().x;
  expect(Math.abs(fast - 4 * slow)).toBeLessThan(1e-3);
  key(h, "l");
  chord(h, "J", { shift: true });
  chord(h, "K", { shift: true });
  expect(Math.abs(v().x - start.x) < 1e-3 && Math.abs(v().y - start.y) < 1e-3).toBe(true);
  key(h, "+");
  expect(Math.abs(v().zoom / start.zoom - 1.25)).toBeLessThan(1e-4);
  key(h, "=");
  key(h, "-");
  key(h, "-");
  expect(Math.abs(v().zoom - start.zoom)).toBeLessThan(1e-4);
  expect(loads(h)).toBe(1);
  for (let i = 0; i < 5; i++) {
    key(h, "right");
    key(h, "+");
  }
  key(h, "0");
  const last = h.graphSent[h.graphSent.length - 1];
  expect(last !== undefined && last.t === "load" && last.reset).toBe(true);
  expect(v()).toEqual(fitted(h));
  expect(h.app.graph.settling).toBe(false);
});

test("tab and n move a focus by degree that lights like hover and enter opens the note", () => {
  const h = graph();
  expect(h.app.graph.lit()).toBeNull();
  key(h, "tab");
  expect(h.app.graph.lit()).toBe(graphNode(h, "Hub"));
  expect(screen(h)).toContain("VIEW  \u25c9 Hub \u00b7 8 links");
  const [column, row] = graphCell(h, "Hub");
  expect(cellText(h, column, row)).toBe("\u25c9");
  key(h, "n");
  expect(h.app.graph.lit()).toBe(graphNode(h, "East"));
  chord(h, "N", { shift: true });
  expect(h.app.graph.lit()).toBe(graphNode(h, "Hub"));
  chord(h, "backTab", { shift: true });
  expect(h.app.graph.lit()).toBe(h.app.graph.model.order[h.app.graph.model.order.length - 1] ?? -1);
  while (h.app.graph.lit() !== graphNode(h, "Nowhere")) {
    key(h, "tab");
  }
  expect(screen(h)).toContain("\u25c9 Nowhere \u00b7 not created yet");
  key(h, "esc");
  expect(h.app.graph.lit()).toBeNull();
  key(h, "tab");
  const [hubX] = graphPosition(h, "Hub");
  chord(h, "right", { shift: true });
  const node = h.app.graph.lit() ?? -1;
  expect(h.app.graph.xs[node] ?? 0).toBeGreaterThan(hubX);
  chord(h, "left", { shift: true });
  const back = h.app.graph.lit() ?? -1;
  expect(h.app.graph.xs[back] ?? 0).toBeLessThan(h.app.graph.xs[node] ?? 0);
  key(h, "esc");
  key(h, "tab");
  key(h, "enter");
  expect(pages(h)).toEqual(["list", "graph", "Hub"]);
  expect(h.app.focus).toBe(NOTE);
  expect(h.graphSent[h.graphSent.length - 1]).toEqual({ t: "pause" });
  vim(h, "Q");
  expect(h.app.focus).toBe(GRAPH);
  expect(pages(h)).toEqual(["list", "graph"]);
  expect(h.app.graph.lit()).toBe(graphNode(h, "Hub"));
  expect(h.app.graph.settling).toBe(false);
  key(h, "esc");
  expect(h.app.graph.lit()).toBeNull();
  key(h, "esc");
  expect(pages(h)).toEqual(["list"]);
  expect(h.app.focus).toBe(LIST);
  showGraph(h);
  key(h, "q");
  expect(pages(h)).toEqual(["list"]);
});

test("enter on a tag filters the list and a missing target creates nothing", () => {
  const h = graph();
  const notes = h.app.notes.length;
  while (h.app.graph.lit() !== graphNode(h, "Nowhere")) {
    key(h, "tab");
  }
  key(h, "enter");
  expect(pages(h)).toEqual(["list", "graph"]);
  expect(h.app.notes.length).toBe(notes);
  expect(lastToast(h) ?? "").toContain("does not exist yet");
  while (h.app.graph.lit() !== graphNode(h, "#topic")) {
    key(h, "tab");
  }
  key(h, "enter");
  expect(pages(h)).toEqual(["list"]);
  expect(h.app.list.filter).toBe("tag:topic");
  settle(h);
  const s = screen(h);
  expect(s.includes("North") && s.includes("South") && !s.includes("Far")).toBe(true);
});

test("slash dims what does not match and tab walks only the matches", () => {
  const h = graph();
  const loaded = loads(h);
  key(h, "/");
  typeText(h, "tag:topic");
  expect(loads(h)).toBe(loaded);
  expect(sorted(graphNodes(h).filter((_, i) => h.app.graph.matches[i] === true))).toEqual(["#topic", "North", "South"]);
  key(h, "enter");
  expect(h.app.focus).toBe(GRAPH);
  expect(screen(h)).toContain("/tag:topic (3 match)");
  const seen: string[] = [];
  for (let i = 0; i < 3; i++) {
    key(h, "tab");
    seen.push(h.app.graph.model.graph.nodes[h.app.graph.lit() ?? -1]?.label ?? "");
  }
  expect(sorted(seen)).toEqual(["#topic", "North", "South"]);
  key(h, "/");
  typeText(h, "ea");
  expect(h.app.graph.matching()).toBe(1);
  key(h, "esc");
  expect(h.app.graph.matches).toEqual([]);
  expect(h.app.graph.filter).toBe("");
  expect(h.app.list.filter).toBe("");
});

test("a focused node outside the view is brought into it", () => {
  const h = graph();
  for (let i = 0; i < 12; i++) {
    key(h, "+");
  }
  for (let i = 0; i < 40; i++) {
    key(h, "right");
  }
  draw(h);
  expect(h.app.graph.canvas.visible).toBe(0);
  key(h, "tab");
  const [x, y] = graphPosition(h, "Hub");
  expect([h.app.graph.view.x, h.app.graph.view.y]).toEqual([x, y]);
  graphCell(h, "Hub");
});

test("the pointer hovers, pans, zooms and clicks", () => {
  const h = graph();
  settle(h);
  const [column, row] = graphCell(h, "East");
  mouse(h, { t: "moved" }, column, row);
  expect(h.app.graph.hovered === null ? null : position(h.app.graph.model, h.app.graph.hovered)).toBe(graphNode(h, "East"));
  expect(h.app.needsDraw()).toBe(true);
  expect(screen(h)).toContain("\u25c9 East \u00b7 4 links");
  settle(h);
  mouse(h, { t: "moved" }, column, row);
  expect(h.app.needsDraw()).toBe(false);
  mouse(h, { t: "moved" }, 1, 1);
  expect(h.app.needsDraw()).toBe(true);
  expect(h.app.graph.hovered).toBeNull();
  settle(h);
  mouse(h, { t: "moved" }, 2, 2);
  expect(h.app.needsDraw()).toBe(false);
  const canvas = h.app.graph.canvas.area;
  const empty: [number, number] = [canvas.x + 1, canvas.y + 1];
  expect(h.app.graph.canvas.nodeAt(empty[0], empty[1])).toBeNull();
  const before = graphCell(h, "Hub");
  drag(h, empty, [empty[0] + 6, empty[1] + 3]);
  expect(graphCell(h, "Hub")).toEqual([before[0] + 6, before[1] + 3]);
  expect(loads(h)).toBe(1);
  const hub = graphCell(h, "Hub");
  const zoom = h.app.graph.view.zoom;
  mouse(h, { t: "scrollUp" }, hub[0], hub[1]);
  expect(h.app.graph.view.zoom).toBeGreaterThan(zoom);
  expect(graphCell(h, "Hub")).toEqual(hub);
  mouse(h, { t: "scrollDown" }, hub[0], hub[1]);
  mouse(h, { t: "scrollDown" }, hub[0], hub[1]);
  expect(h.app.graph.view.zoom).toBeLessThan(zoom);
  expect(graphCell(h, "Hub")).toEqual(hub);
  const far = graphCell(h, "Far");
  const place = graphPosition(h, "Far");
  const sent = h.graphSent.length;
  drag(h, far, [far[0] + 2, far[1] + 1]);
  expect(graphCell(h, "Far")).toEqual([far[0] + 2, far[1] + 1]);
  expect(graphPosition(h, "Far")).toEqual(place);
  expect(h.graphSent.length).toBe(sent);
  expect(pages(h)).toEqual(["list", "graph"]);
  const far2 = graphCell(h, "Far");
  mouse(h, { t: "moved" }, 0, 0);
  click(h, far2[0], far2[1]);
  expect(pages(h)).toEqual(["list", "graph"]);
  expect(h.app.graph.focusedNode()).toBe(graphNode(h, "Far"));
  advance(h, DOUBLE_CLICK_MS + 1);
  click(h, far2[0], far2[1]);
  expect(pages(h)).toEqual(["list", "graph"]);
  click(h, far2[0], far2[1]);
  expect(pages(h)).toEqual(["list", "graph", "Far"]);
  expect(h.app.focus).toBe(NOTE);
  vim(h, "Q");
  const c2 = h.app.graph.canvas.area;
  click(h, c2.x + 1, c2.y + 1);
  expect(h.app.graph.focused).toBeNull();
  click(h, 2, 0);
  expect(pages(h)).toEqual(["list"]);
});

test("a settled graph asks for nothing and a hidden one is paused", () => {
  const h = graph();
  settle(h);
  expect(h.app.graph.settling).toBe(false);
  expect(h.graph.running()).toBe(false);
  expect(h.app.nextDeadline()).toBeNull();
  expect(loads(h)).toBe(1);
  event(h, { t: "tick" });
  mouse(h, { t: "moved" }, 0, 0);
  expect(h.app.needsDraw()).toBe(false);
  expect(h.graphSent.length).toBe(1);
  open(h, "Alone");
  expect(h.graphSent[h.graphSent.length - 1]).toEqual({ t: "pause" });
  const sent = h.graphSent.length;
  paste(h, "[[Hub]] ");
  advance(h, AUTOSAVE_MS);
  expect(h.graphSent.length).toBe(sent);
  showGraph(h);
  expect(h.graphSent.length).toBe(sent + 1);
  expect(graphNodes(h)).toContain("Alone");
  expect(h.app.graph.settling).toBe(false);
  settle(h);
  const stale = h.app.graph.generation - 1;
  const before = h.app.graph.xs.slice();
  event(h, { t: "graph", event: { t: "frame", generation: stale, xs: new Float32Array([0]), ys: new Float32Array([0]), settled: true } });
  expect(h.app.needsDraw()).toBe(false);
  expect(h.app.graph.xs).toEqual(before);
  const commands = h.app.quit();
  expect(commands.some((c) => c.t === "quit")).toBe(true);
  expect(commands.some((c) => c.t === "graph" && c.request.t === "load")).toBe(false);
});

test("the graph fits whatever room it is given", () => {
  const h = graph();
  resize(h, 80, 24);
  draw(h);
  expect(h.app.graph.canvas.visible).toBe(9);
  expect(h.app.graph.view).toEqual(fitted(h));
  expect(screen(h)).toContain("hjkl  +/-  Tab  \u23ce open  q");
  key(h, "right");
  const moved = { ...h.app.graph.view };
  resize(h, 100, 30);
  draw(h);
  expect(h.app.graph.view).toEqual(moved);
  for (const [w, ht] of [[40, 6], [20, 3], [8, 2], [1, 1]] satisfies [number, number][]) {
    resize(h, w, ht);
    draw(h);
    key(h, "tab");
    draw(h);
  }
});

test("nothing linked shows the invitation", () => {
  const h = Harness.withNotes(120, 40, []);
  showGraph(h);
  expect(graphNodes(h)).toEqual([]);
  const s = screen(h);
  expect(s).toContain(NO_LINKS);
  expect(s).toContain("0 notes \u00b7 0 links");
  key(h, "enter");
  key(h, "tab");
  expect(pages(h)).toEqual(["list", "graph"]);
});

test("a handwritten node opens its page", () => {
  const h = Harness.withNotes(120, 40, [["A", "[[hnote:page-1]] [[B]]"], ["B", "[[A]]"]]);
  showGraph(h);
  const other = graphNodes(h).find((l) => l !== "A" && l !== "B");
  if (other === undefined) {
    return;
  }
  const [column, row] = graphCell(h, other);
  click(h, column, row);
  click(h, column, row);
  expect(lastToast(h)).not.toBe(CANNOT_OPEN);
  expect(pages(h)).toEqual(["list", "graph", "hnote"]);
});

test("by default the graph is desktop's: no tags, no orphans", () => {
  const h = Harness.withNotes(120, 40, NOTES);
  showGraph(h);
  expect(sorted(graphNodes(h))).toEqual(["East", "Far", "Hub", "North", "Nowhere", "South", "West"]);
  expect(screen(h)).toContain("6 notes \u00b7 11 links");
});
