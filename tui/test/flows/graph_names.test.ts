import { expect, test } from "bun:test";
import { AUTOSAVE_MS } from "../../src/app/app";
import { NO_LINKS } from "../../src/app/graph/flow";
import { advance, key, open, paste, screen, stored, typeText, vim } from "../kit/drive";
import { append } from "../kit/files";
import { Harness } from "../kit/harness";
import { region } from "../kit/look";
import { graphDot, graphLabels, graphNodes, graphPosition, set, showGraph } from "../kit/graph";

function rewrite(h: Harness, title: string, text: string): void {
  open(h, title);
  vim(h, "ggdGi");
  paste(h, text);
  vim(h, "<Esc>");
  advance(h, AUTOSAVE_MS);
  expect(stored(h, title)).toBe(text);
}

function linkTo(h: Harness, from: string, to: string): void {
  open(h, from);
  append(h);
  typeText(h, `\n[[${to}`);
  const popup = h.app.note?.completion ?? null;
  expect(popup === null ? null : (popup.labels()[0] ?? null)).toBe(to);
  key(h, "enter");
  advance(h, AUTOSAVE_MS);
  expect(stored(h, from) ?? "").toContain(`[[${to}]]`);
}

function openGraph(h: Harness): string[] {
  showGraph(h);
  return graphLabels(h);
}

test("the graph paints names only for linked nodes and hides them after unlinking", () => {
  const [name, isolated, source] = ["named-node", "isolated", "source"];
  const first = Harness.withNotes(120, 40, [[isolated, isolated], [name, name], [source, source]]);
  set(first, "graph.orphans", "false");
  let h = first.relaunch();
  showGraph(h);
  expect(graphNodes(h)).toEqual([]);
  expect(screen(h)).toContain(NO_LINKS);
  expect(screen(h)).toContain("0 notes \u00b7 0 links");
  linkTo(h, source, name);
  let labels = openGraph(h);
  expect(graphNodes(h).length).toBe(2);
  expect(screen(h)).toContain("2 notes \u00b7 1 link");
  expect(labels).toEqual([]);
  let drawn = region(h, h.app.graph.canvas.area);
  expect(!drawn.includes(source) && !drawn.includes(name) && !drawn.includes(isolated)).toBe(true);
  expect(graphNodes(h)).not.toContain(isolated);
  linkTo(h, name, source);
  labels = openGraph(h);
  expect(labels.includes(name) && labels.includes(source)).toBe(true);
  expect(labels).not.toContain(isolated);
  drawn = region(h, h.app.graph.canvas.area);
  expect(drawn.includes(name) && drawn.includes(source) && !drawn.includes(isolated)).toBe(true);
  rewrite(h, source, source);
  h = h.relaunch();
  labels = openGraph(h);
  expect(graphNodes(h).length).toBe(2);
  expect(labels).toEqual([]);
  expect(stored(h, isolated)).toBe(isolated);
  expect(h.app.notes.length).toBe(3);
});

const PAIRS = 6;
const SPOKES = 18;

test("unlinked groups settle beside the rest of the graph instead of off canvas", () => {
  const notes: [string, string][] = [["Hub", Array.from({ length: SPOKES }, (_, i) => `[[Hub ${String(i)}]]`).join(" ")]];
  for (let i = 0; i < SPOKES; i++) {
    notes.push([`Hub ${String(i)}`, "[[Hub]]"]);
  }
  for (let p = 0; p < PAIRS; p++) {
    notes.push([`Pair ${String(p)} A`, `[[Pair ${String(p)} B]]`], [`Pair ${String(p)} B`, `[[Pair ${String(p)} A]]`]);
  }
  const first = Harness.withNotes(120, 40, notes);
  set(first, "graph.orphans", "false");
  const h = first.relaunch();
  showGraph(h);
  expect(h.app.graph.settling).toBe(false);
  expect(graphNodes(h).length).toBe(SPOKES + 1 + PAIRS * 2);
  expect(screen(h)).toContain("31 notes \u00b7 48 links");
  const c = h.app.graph.canvas.area;
  const [width, height] = [c.width * 2, c.height * 4];
  expect(h.app.graph.canvas.visible).toBe(SPOKES + 1 + PAIRS * 2);
  for (const label of graphNodes(h)) {
    const [x, y] = graphDot(h, label);
    expect(x >= 0 && x < width && y >= 0 && y < height).toBe(true);
  }
  const labels = graphLabels(h);
  expect(labels).toContain("Hub");
  for (let p = 0; p < PAIRS; p++) {
    expect(labels.includes(`Pair ${String(p)} A`) || labels.includes(`Pair ${String(p)} B`)).toBe(true);
  }
  const gaps = Array.from({ length: PAIRS }, (_, p) => {
    const a = graphDot(h, `Pair ${String(p)} A`);
    const b = graphDot(h, `Pair ${String(p)} B`);
    return Math.hypot(a[0] - b[0], a[1] - b[1]);
  });
  expect(Math.min(...gaps)).toBeGreaterThan(6);
  const farthest = Math.max(...graphNodes(h).map((l) => Math.hypot(...graphPosition(h, l))));
  expect(farthest >= 150 && farthest < 330).toBe(true);
});
