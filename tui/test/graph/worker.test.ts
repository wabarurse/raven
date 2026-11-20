import { expect, test } from "bun:test";
import { NoteIndex, type Note } from "../../src/core/knowledge";
import { DEFAULT_GRAPH_SETTINGS, GraphWorker, newest, STEPS_PER_FRAME, type GraphRequest, type GraphSettings } from "../../src/app/graph/model";
import { SETTLE_STEPS } from "../../src/app/graph/sim";
import { GraphRunner } from "../../src/runtime/graphRunner";
import type { Event } from "../../src/app/event";

function note(id: string, title: string, content: string): Note {
  return { id, title, content, isBookmarked: false, isPublic: false, createdAt: "2026-11-13T00:00:00.000Z", updatedAt: "2026-11-13T00:00:00.000Z" };
}

function triangle(): NoteIndex {
  return new NoteIndex([note("a", "Alpha", "[[Beta]] [[Gamma]] #topic"), note("b", "Beta", "[[Gamma]]"), note("c", "Gamma", ""), note("d", "Alone", "")]);
}

const settings = (over: Partial<GraphSettings> = {}): GraphSettings => ({ ...DEFAULT_GRAPH_SETTINGS, groups: [], ...over });

function load(generation: number, index: NoteIndex, s: GraphSettings, reset = false): GraphRequest {
  return { t: "load", generation, index, settings: s, reset, extra: { files: [], hnotes: [], links: [] } };
}

test("a load builds the model and settles", () => {
  const w = new GraphWorker();
  const events = w.handle(load(1, triangle(), settings()));
  const built = events[0];
  expect(events.length).toBe(1);
  if (built === undefined || built.t !== "built") {
    throw new Error("built");
  }
  expect([built.generation, built.changed, built.settled]).toEqual([1, true, false]);
  expect(built.model.graph.nodes.map((n) => n.label)).toEqual(["Alpha", "Beta", "Gamma"]);
  expect(built.model.ends).toEqual([[0, 1], [0, 2], [1, 2]]);
  expect(built.model.neighbors[2]).toEqual([0, 1]);
  expect(built.xs.length).toBe(3);
  expect(w.running()).toBe(true);
  const frame = w.settle();
  expect(frame !== null && frame.t === "frame" && frame.settled).toBe(true);
  expect(w.running()).toBe(false);
  expect(w.settle()).toBeNull();
  expect(w.advance(false)).toBeNull();
});

test("the same graph keeps its layout and a new node keeps the old places", () => {
  const w = new GraphWorker();
  const index = triangle();
  w.handle(load(1, index, settings()));
  const settled = w.settle();
  const again = w.handle(load(2, index, settings({ arrows: true })))[0];
  expect(again !== undefined && again.t === "built" && !again.changed && again.settled).toBe(true);
  expect(again?.xs).toEqual(settled?.xs ?? new Float32Array(0));
  expect(w.running()).toBe(false);
  const repel = w.handle(load(3, index, settings({ repel: 800 })))[0];
  expect(repel !== undefined && repel.t === "built" && !repel.changed && !repel.settled).toBe(true);
  w.settle();
  const reset = w.handle(load(4, index, settings({ repel: 800 }), true))[0];
  expect(reset !== undefined && reset.t === "built" && !reset.changed && !reset.settled).toBe(true);
  const before = w.settle();
  const grown = w.handle(load(5, index, settings({ orphans: true, repel: 800 })))[0];
  if (grown === undefined || grown.t !== "built" || before === null) {
    throw new Error("built");
  }
  expect(grown.changed).toBe(true);
  expect(grown.model.graph.nodes.length).toBe(4);
  grown.model.graph.nodes.forEach((n, at) => {
    const was = ["Alpha", "Beta", "Gamma"].indexOf(n.label);
    if (was >= 0) {
      expect([grown.xs[at], grown.ys[at]]).toEqual([before.xs[was], before.ys[was]]);
    }
  });
});

test("tab order is most links first then by name", () => {
  const built = new GraphWorker().handle(load(1, triangle(), settings({ tags: true })))[0];
  if (built === undefined || built.t !== "built") {
    throw new Error("built");
  }
  expect(built.model.order.map((i) => built.model.graph.nodes[i]?.label)).toEqual(["Alpha", "Beta", "Gamma", "#topic"]);
});

test("only the newest load of a batch is carried out", () => {
  const index = triangle();
  const kept = newest([load(1, index, settings()), { t: "pause" }, load(2, index, settings())]);
  expect(kept.map((r) => (r.t === "load" ? r.generation : 0))).toEqual([0, 2]);
});

test("the runner publishes frames until settled and then sleeps", async () => {
  const got: Event[] = [];
  let settledAt: (() => void) | null = null;
  const settled = new Promise<void>((resolve) => {
    settledAt = resolve;
  });
  const runner = new GraphRunner((e) => {
    got.push(e);
    if (e.t === "graph" && e.event.t === "frame" && e.event.settled && settledAt !== null) {
      settledAt();
    }
  });
  runner.request(load(1, triangle(), settings()));
  await settled;
  expect(got.some((e) => e.t === "graph" && e.event.t === "built")).toBe(true);
  expect(got.filter((e) => e.t === "graph" && e.event.t === "frame").length).toBe(Math.ceil(SETTLE_STEPS / STEPS_PER_FRAME));
  const count = got.length;
  await Bun.sleep(150);
  expect(got.length).toBe(count);
  runner.stop();
});
