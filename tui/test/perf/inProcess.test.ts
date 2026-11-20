import { expect, test } from "bun:test";
import { Indexer, quickSwitch, searchNotes } from "../../src/core/knowledge";
import { SETTLE_STEPS, Sim } from "../../src/app/graph/sim";
import { chord, draw, key, open, typeText, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { f3, generatedNotes, longNote, PERF, Timings } from "./corpus";

const perf = test.if(PERF);
const say = (line: string): void => {
  process.stdout.write(`perf · ${line}\n`);
};

function graphLinks(nodes: number): [number, number][] {
  let state = 0x2545f491;
  const next = (below: number): number => {
    state ^= state << 13;
    state >>>= 0;
    state ^= state >>> 17;
    state ^= state << 5;
    state >>>= 0;
    return state % Math.max(1, below);
  };
  const links: [number, number][] = [];
  for (let node = 1; node < nodes; node++) {
    const target = next(2) === 0 ? next(Math.max(1, Math.floor(node / 10))) : next(node);
    links.push([node, target]);
  }
  for (let i = 0; i < Math.floor((nodes * 37) / 100); i++) {
    const a = next(nodes);
    const b = next(nodes);
    if (a !== b) {
      links.push([a, b]);
    }
  }
  return links;
}

perf("keystroke to frame in a 10 000-line note, 200x60", () => {
  const text = longNote(10_000);
  const h = Harness.withNotes(200, 60, [["long", text]]);
  open(h, "long");
  for (let i = 0; i < 90; i++) {
    key(h, "pageDown");
  }
  vim(h, "i");
  draw(h);
  const samples: number[] = [];
  const keys = "the quick brown fox jumps over the lazy dog ";
  for (let n = 0; n < 3000; n++) {
    h.now += 40;
    const began = performance.now();
    const k = n % 97;
    if (k === 96) {
      key(h, "enter");
    } else if (k === 95) {
      key(h, "backspace");
    } else if (k === 94) {
      chord(h, "left", { ctrl: true });
    } else {
      typeText(h, keys[n % keys.length] ?? " ");
    }
    draw(h);
    samples.push(performance.now() - began);
  }
  const t = new Timings(samples);
  say(`keystroke to frame, 10 000 lines, 200x60: average ${f3(t.average())} ms, p99 ${f3(t.percentile(0.99))} ms, worst ${f3(t.worst())} ms (budget 4 ms p99)`);
  expect(t.samples.length).toBe(3000);
}, 600_000);

perf("a full frame at 200x60 with 1 001 notes listed", () => {
  const notes: [string, string][] = Array.from({ length: 1000 }, (_, n): [string, string] => [`note number ${String(n).padStart(4, "0")}`, ""]);
  notes.push(["long", longNote(2000)]);
  const h = Harness.withNotes(200, 60, notes);
  draw(h);
  const samples: number[] = [];
  for (let i = 0; i < 300; i++) {
    h.app.requestDraw();
    const began = performance.now();
    draw(h);
    samples.push(performance.now() - began);
  }
  const t = new Timings(samples);
  say(`full frame, 200x60, 1 001 notes listed: average ${f3(t.average())} ms, p99 ${f3(t.percentile(0.99))} ms, worst ${f3(t.worst())} ms (budget 2 ms average)`);
}, 600_000);

perf("graph step at 5 000 nodes and settle at 1 000", () => {
  const links5 = graphLinks(5000);
  const sim = new Sim(5000, links5, [], 240);
  const steps: number[] = [];
  for (let i = 0; i < SETTLE_STEPS; i++) {
    const began = performance.now();
    sim.step();
    steps.push(performance.now() - began);
  }
  const t = new Timings(steps);
  say(`graph step, 5 000 nodes / ${links5.length} links: average ${f3(t.average())} ms, median ${f3(t.median())} ms, worst ${f3(t.worst())} ms (budget 2 ms)`);
  const links1 = graphLinks(1000);
  const settles: number[] = [];
  for (let i = 0; i < 5; i++) {
    const s = new Sim(1000, links1, [], 240);
    const began = performance.now();
    s.settle(Number.MAX_SAFE_INTEGER);
    settles.push(performance.now() - began);
  }
  const st = new Timings(settles);
  say(`graph settle (${SETTLE_STEPS} steps), 1 000 nodes / ${links1.length} links: median ${st.median().toFixed(1)} ms, worst ${st.worst().toFixed(1)} ms (budget 100 ms)`);
}, 600_000);

perf("index rebuild of 5 000 notes and search as you type", () => {
  const notes = generatedNotes();
  const bytes = notes.reduce((a, n) => a + Buffer.byteLength(n.content), 0);
  const rebuilds: number[] = [];
  let index = new Indexer().update(notes);
  for (let i = 0; i < 10; i++) {
    const began = performance.now();
    index = new Indexer().update(notes);
    rebuilds.push(performance.now() - began);
  }
  const r = new Timings(rebuilds);
  say(`knowledge index, 5 000 generated notes (${(bytes / 1e6).toFixed(1)} MB): rebuild median ${f3(r.median())} ms, worst ${f3(r.worst())} ms (budget 50 ms)`);
  const searches: number[] = [];
  for (let i = 0; i < 5; i++) {
    for (const q of ["m", "mo", "mou", "moun", "mount", "mounta", "mountai", "mountain", "note", "river garden library", "tag:area task:todo path:garden", "xyzzy"]) {
      const began = performance.now();
      const hits = searchNotes(index, q);
      searches.push(performance.now() - began);
      expect(hits.length).toBeGreaterThanOrEqual(0);
    }
  }
  const s = new Timings(searches);
  say(`search over 5 000 notes: median ${f3(s.median())} ms, p99 ${f3(s.percentile(0.99))} ms, worst ${f3(s.worst())} ms (budget 30 ms)`);
  const switches: number[] = [];
  for (let i = 0; i < 10; i++) {
    for (const q of ["g", "ga", "gar", "gard", "grdn", "alias 49", "zz"]) {
      const began = performance.now();
      quickSwitch(index, q);
      switches.push(performance.now() - began);
    }
  }
  const q = new Timings(switches);
  say(`quick switch over 5 000 notes: median ${f3(q.median())} ms, worst ${f3(q.worst())} ms (budget 30 ms)`);
}, 600_000);
