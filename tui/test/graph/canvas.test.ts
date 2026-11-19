import { expect, test } from "bun:test";
import { DIM, dot, fitView, glyph, hex, MAX_FIT_ZOOM, mix, nodeColor, sizeStep, weight, world, zoomAt, defaultViewport, type Viewport } from "../../src/app/graph/canvas";
import { Canvas, type Look } from "../../src/app/graph/draw";
import { DEFAULT_GRAPH_SETTINGS, modelOf, type GraphNode, type GraphSettings, type Model } from "../../src/app/graph/model";
import { countsText, grouped } from "../../src/app/graph/screen";
import { Buffer, rgb } from "../../src/view/buffer";
import { Theme } from "../../src/view/theme";

function node(id: string, degree: number): GraphNode {
  return { id: `note:${id}`, label: id, type: "note", val: degree + 1, degree, missing: false, tags: null, color: null };
}

const link = (a: string, b: string): { source: string; target: string; directed: boolean } => ({ source: `note:${a}`, target: `note:${b}`, directed: true });

function triple(): Model {
  return modelOf({ nodes: [node("hub", 2), node("left", 1), node("right", 1)], links: [link("hub", "left"), link("hub", "right")] });
}

const settings = (over: Partial<GraphSettings> = {}): GraphSettings => ({ ...DEFAULT_GRAPH_SETTINGS, groups: [], ...over });

function look(model: Model, xs: number[], ys: number[], view: Viewport, s: GraphSettings, lit: number | null = null): Look {
  return { model, xs: new Float32Array(xs), ys: new Float32Array(ys), view, settings: s, lit, allLabels: false, matches: [], theme: Theme.truecolor() };
}

function drawn(l: Look, size: [number, number]): [Canvas, string, Buffer] {
  const area = { x: 0, y: 0, width: size[0], height: size[1] };
  const buffer = new Buffer(area);
  const canvas = new Canvas();
  canvas.draw(l, buffer, area);
  let text = "";
  for (let y = 0; y < size[1]; y++) {
    let line = "";
    for (let x = 0; x < size[0]; x++) {
      line += buffer.cell(x, y)?.symbol ?? " ";
    }
    text += `${line.trimEnd()}\n`;
  }
  return [canvas, text, buffer];
}

test("a world point and its cell convert both ways", () => {
  const view = { x: 10, y: -4, zoom: 0.5 };
  const size: [number, number] = [40, 10];
  expect(dot(view, size, 10, -4)).toEqual([40, 20]);
  const [x, y] = world(view, size, 20, 5);
  expect(dot(view, size, x, y)).toEqual([41, 22]);
  const zoomed = { ...view };
  zoomAt(zoomed, size, 3, 8, 2);
  expect(zoomed.zoom).toBe(1);
  const before = world(view, size, 3, 8);
  const after = world(zoomed, size, 3, 8);
  expect(Math.abs(before[0] - after[0]) < 1e-3 && Math.abs(before[1] - after[1]) < 1e-3).toBe(true);
});

test("fit shows every node and stops zooming in", () => {
  const xs = [-300, 300, 0];
  const ys = [-100, 100, 0];
  const size: [number, number] = [80, 24];
  const view = fitView(xs, ys, size);
  for (let i = 0; i < 3; i++) {
    const [x, y] = dot(view, size, xs[i] ?? 0, ys[i] ?? 0);
    expect(x >= 2 && x < 158 && y >= 2 && y < 94).toBe(true);
  }
  expect(fitView([5], [5], size).zoom).toBe(MAX_FIT_ZOOM);
  expect(fitView([], [], size)).toEqual(defaultViewport());
  expect(fitView([NaN], [1], size)).toEqual(defaultViewport());
});

test("links are braille, nodes are glyphs and only the hub is named", () => {
  const [canvas, text] = drawn(look(triple(), [0, -40, 40], [0, 0, 10], { x: 0, y: 0, zoom: 0.5 }, settings()), [40, 9]);
  expect(canvas.visible).toBe(3);
  expect(text.split("\n")[4]).toContain("\u25cf hub");
  expect(text.includes("left") || text.includes("right")).toBe(false);
  expect(text.split("\u2022").length - 1).toBe(2);
  expect([...text].some((c) => c >= "\u2801" && c <= "\u28ff")).toBe(true);
  expect(canvas.labels.length).toBe(1);
  const cell = canvas.cellOfNode(0);
  expect(cell).not.toBeNull();
  if (cell !== null) {
    expect(canvas.nodeAt(cell[0], cell[1])).toBe(0);
    expect(canvas.nodeAt(cell[0] - 1, cell[1])).toBe(0);
    expect(canvas.nodeAt(cell[0], cell[1] + 2)).toBeNull();
  }
});

test("the labels setting and the zoom hide names", () => {
  const view = { x: 0, y: 0, zoom: 0.5 };
  const far = { ...view, zoom: 0.05 };
  expect(drawn(look(triple(), [0, -40, 40], [0, 0, 10], view, settings({ labels: 0 })), [40, 9])[1]).not.toContain("hub");
  expect(drawn(look(triple(), [0, -40, 40], [0, 0, 10], far, settings({ labels: 1 })), [40, 9])[1]).not.toContain("hub");
  expect(drawn(look(triple(), [0, -40, 40], [0, 0, 10], far, settings({ labels: 2 })), [40, 9])[1]).toContain("hub");
});

test("a name that would cover another is skipped", () => {
  const model = modelOf({ nodes: [node("first", 3), node("second", 2), node("x", 1)], links: [link("first", "second"), link("first", "x"), link("second", "first")] });
  const [canvas, text] = drawn(look(model, [0, 4, -30], [0, 0, 0], { x: 0, y: 0, zoom: 1 }, settings()), [18, 1]);
  expect(canvas.labels.length).toBe(1);
  expect(canvas.labels[0]?.node).toBe(0);
  expect(text.includes("first") && !text.includes("second")).toBe(true);
});

test("arrows point at the target and sizes follow the radius", () => {
  const [, text] = drawn(look(triple(), [0, -40, 0], [0, 0, 30], { x: 0, y: 0, zoom: 1 }, settings({ arrows: true })), [100, 20]);
  expect(text).toContain("\u25c2");
  expect(text).toContain("\u25be");
  expect([sizeStep(1), sizeStep(2), sizeStep(3)]).toEqual([0, 1, 2]);
  expect(glyph("circle", 0)).toEqual(["\u2022", false]);
  expect(glyph("diamond", 1)).toEqual(["\u25c6", false]);
  expect(glyph("square", 2)).toEqual(["\u25a0", true]);
  expect(sizeStep(weight(node("n", 0), settings({ nodeSize: 3 })))).toBeGreaterThan(sizeStep(weight(node("n", 0), settings())));
});

test("colours follow scope, groups and kind", () => {
  const note = node("n", 1);
  expect(nodeColor(note, settings())).toEqual(hex("#6ea8fe") ?? [0, 0, 0]);
  expect(nodeColor(note, settings({ scope: "notes" }))).toEqual([0xb3, 0xb3, 0xb3]);
  expect(nodeColor({ ...note, missing: true }, settings({ scope: "notes" }))).toEqual([0x66, 0x66, 0x66]);
  expect(nodeColor({ ...note, missing: true, color: "#102030" }, settings({ scope: "notes" }))).toEqual([0x10, 0x20, 0x30]);
  expect(hex("#12345")).toBeNull();
  expect(hex("123456")).toBeNull();
});

test("hovering dims everything but the node and its neighbours", () => {
  const model = modelOf({ nodes: [node("hub", 2), node("left", 1), node("right", 1), node("far", 1), node("away", 1)], links: [link("hub", "left"), link("hub", "right"), link("far", "away")] });
  const [canvas, , buffer] = drawn(look(model, [0, -40, 40, -40, 40], [0, 0, 0, 12, 12], { x: 0, y: 0, zoom: 0.5 }, settings({ scope: "notes" }), 1), [60, 9]);
  const color = (n: number): number => {
    const cell = canvas.cellOfNode(n);
    return cell === null ? -99 : (buffer.cell(cell[0], cell[1])?.fg ?? -99);
  };
  expect(color(1)).toBe(rgb(0xa8, 0x8b, 0xfa));
  expect(color(0)).toBe(rgb(0xb3, 0xb3, 0xb3));
  const d = mix([0xb3, 0xb3, 0xb3], DIM);
  expect(color(2)).toBe(rgb(d[0], d[1], d[2]));
  expect(color(3)).toBe(color(2));
});

test("counts group thousands and drop from the end to fit", () => {
  expect(grouped(7)).toBe("7");
  expect(grouped(1024)).toBe("1 024");
  expect(grouped(1_234_567)).toBe("1 234 567");
  const counts = { notes: 312, hnotes: 0, files: 0, tags: 41, links: 1024 };
  expect(countsText(counts, 80)).toBe("312 notes \u00b7 41 tags \u00b7 1 024 links");
  expect(countsText(counts, 22)).toBe("312 notes \u00b7 41 tags");
  expect(countsText(counts, 10)).toBe("312 notes");
  expect(countsText({ notes: 1, hnotes: 0, files: 0, tags: 0, links: 1 }, 80)).toBe("1 note \u00b7 1 link");
});
