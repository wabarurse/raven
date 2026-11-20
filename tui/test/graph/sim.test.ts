import { expect, test } from "bun:test";
import { z } from "zod";
import { ALPHA_DECAY, ALPHA_MIN, SETTLE_STEPS, Sim, VELOCITY_KEEP } from "../../src/app/graph/sim";
import { expected } from "../golden/load";

const Pair = z.tuple([z.number(), z.number()]);
const Frame = z.object({ tick: z.number(), alpha: z.number(), positions: z.array(Pair).nullable(), shape: z.object({ radius: z.number(), gyration: z.number(), linkLength: z.number() }) });
const Case = z.object({ name: z.string(), nodes: z.number(), links: z.array(Pair), repel: z.number(), theta: z.number(), start: z.array(Pair), frames: z.array(Frame) });
const Golden = z.object({ alphaDecay: z.number(), velocityDecay: z.number(), cases: z.array(Case) });
const golden = expected("graphSim", Golden);

function simOf(c: z.infer<typeof Case>): Sim {
  const sim = new Sim(c.nodes, c.links, [], c.repel);
  sim.setTheta(c.theta);
  return sim;
}

function shape(sim: Sim, links: [number, number][]): [number, number, number] {
  let radius = 0;
  let spread = 0;
  for (let i = 0; i < sim.length; i++) {
    const r = Math.hypot(sim.xs[i] ?? 0, sim.ys[i] ?? 0);
    radius = Math.max(radius, r);
    spread += r * r;
  }
  let length = 0;
  for (const [a, b] of links) {
    length += Math.hypot((sim.xs[a] ?? 0) - (sim.xs[b] ?? 0), (sim.ys[a] ?? 0) - (sim.ys[b] ?? 0));
  }
  return [radius, Math.sqrt(spread / Math.max(1, sim.length)), links.length === 0 ? 0 : length / links.length];
}

test("the constants are the desktop's", () => {
  expect(Math.fround(golden.alphaDecay)).toBe(ALPHA_DECAY);
  expect(Math.fround(1 - golden.velocityDecay)).toBe(VELOCITY_KEEP);
  let alpha = 1;
  for (let i = 0; i < SETTLE_STEPS; i++) {
    alpha -= alpha * ALPHA_DECAY;
  }
  expect(alpha).toBeLessThan(ALPHA_MIN);
});

test("nodes start on d3's spiral", () => {
  for (const c of golden.cases) {
    const sim = simOf(c);
    c.start.forEach(([x, y], i) => {
      expect(Math.abs((sim.xs[i] ?? 0) - x)).toBeLessThan(1e-3);
      expect(Math.abs((sim.ys[i] ?? 0) - y)).toBeLessThan(1e-3);
    });
  }
});

test("every pair summed, the positions are d3's", () => {
  let compared = 0;
  for (const c of golden.cases.filter((c) => c.theta === 0)) {
    const sim = simOf(c);
    let done = 0;
    for (const frame of c.frames) {
      for (; done < frame.tick; done++) {
        sim.step();
      }
      expect(Math.abs(sim.alpha() - frame.alpha)).toBeLessThan(1e-5);
      const tolerance = frame.tick <= 10 ? 0.005 : 0.05;
      (frame.positions ?? []).forEach(([x, y], i) => {
        expect(Math.abs((sim.xs[i] ?? 0) - x)).toBeLessThanOrEqual(tolerance);
        expect(Math.abs((sim.ys[i] ?? 0) - y)).toBeLessThanOrEqual(tolerance);
        compared += 1;
      });
    }
  }
  expect(compared).toBeGreaterThan(300);
});

test("with barnes-hut the settled shape is d3's", () => {
  let compared = 0;
  for (const c of golden.cases) {
    const sim = simOf(c);
    sim.setTheta(0.9);
    const frame = c.frames[c.frames.length - 1];
    if (frame === undefined) {
      continue;
    }
    for (let i = 0; i < frame.tick; i++) {
      sim.step();
    }
    const [radius, gyration, linkLength] = shape(sim, c.links);
    const want = frame.shape;
    expect(Math.abs(radius - want.radius)).toBeLessThanOrEqual(want.radius * 0.15 + 0.05);
    expect(Math.abs(gyration - want.gyration)).toBeLessThanOrEqual(want.gyration * 0.08 + 0.05);
    expect(Math.abs(linkLength - want.linkLength)).toBeLessThanOrEqual(want.linkLength * 0.08 + 0.05);
    expect([...sim.xs, ...sim.ys].every(Number.isFinite)).toBe(true);
    compared += 1;
  }
  expect(compared).toBeGreaterThanOrEqual(11);
});

test("the quadtree sums nearly what the pairs sum", () => {
  const links: [number, number][] = Array.from({ length: 399 }, (_, i) => [i + 1, Math.floor((i + 1) / 3)]);
  const exact = new Sim(400, links, [], 240);
  exact.setTheta(0);
  const tree = new Sim(400, links, [], 240);
  exact.step();
  tree.step();
  let worst = 0;
  let size = 0;
  for (let i = 0; i < 400; i++) {
    worst = Math.max(worst, Math.hypot((exact.xs[i] ?? 0) - (tree.xs[i] ?? 0), (exact.ys[i] ?? 0) - (tree.ys[i] ?? 0)));
    size = Math.max(size, Math.abs(exact.xs[i] ?? 0), Math.abs(exact.ys[i] ?? 0));
  }
  expect(worst).toBeLessThan(size / 50);
  expect(worst).toBeGreaterThan(0);
});

test("nodes in one place part and stay finite", () => {
  const placed: [number, number][] = Array.from({ length: 50 }, () => [0, 0]);
  const sim = new Sim(50, [[0, 1], [1, 2]], placed, 240);
  sim.settle(SETTLE_STEPS);
  expect(sim.settled()).toBe(true);
  expect([...sim.xs, ...sim.ys].every(Number.isFinite)).toBe(true);
  let apart = 0;
  for (let i = 1; i < 50; i++) {
    apart += Math.hypot((sim.xs[i] ?? 0) - (sim.xs[0] ?? 0), (sim.ys[i] ?? 0) - (sim.ys[0] ?? 0)) > 1 ? 1 : 0;
  }
  expect(apart).toBe(49);
});

test("links to missing nodes are dropped and an empty graph steps", () => {
  const sim = new Sim(2, [[0, 1], [1, 7]], [], 240);
  sim.step();
  expect([...sim.xs].every(Number.isFinite)).toBe(true);
  const empty = new Sim(0, [], [], 240);
  expect(empty.settle(1000)).toBe(SETTLE_STEPS);
  expect(empty.length).toBe(0);
});
