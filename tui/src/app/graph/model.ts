import { buildGraph, DEFAULT_GRAPH_SETTINGS, type GraphSettings } from "../../../../shared/graph/src/model";
import type { EntityLink } from "../../../../shared/graph/src/degree";
import { noteAttachmentReferences, type NoteIndex } from "../../core/knowledge";
import { Sim, SETTLE_STEPS } from "./sim";

export type { GraphSettings, EntityLink };
export { DEFAULT_GRAPH_SETTINGS };

export type GraphNode = { id: string; label: string; type: string; val: number; degree: number; missing: boolean; tags: string[] | null; color: string | null };
export type GraphLink = { source: string; target: string; directed: boolean };
export type Graph = { nodes: GraphNode[]; links: GraphLink[] };

export type Model = { graph: Graph; ends: [number, number][]; neighbors: number[][]; order: number[] };

export const EMPTY_MODEL: Model = { graph: { nodes: [], links: [] }, ends: [], neighbors: [], order: [] };

export type Extra = { files: [string, string, string][]; hnotes: [string, string][]; links: EntityLink[] };

export function modelOf(graph: Graph): Model {
  const at = new Map<string, number>(graph.nodes.map((n, i) => [n.id, i]));
  const ends: [number, number][] = [];
  for (const link of graph.links) {
    const s = at.get(link.source);
    const t = at.get(link.target);
    if (s !== undefined && t !== undefined) {
      ends.push([s, t]);
    }
  }
  const neighbors: number[][] = graph.nodes.map(() => []);
  for (const [s, t] of ends) {
    const ns = neighbors[s];
    const nt = neighbors[t];
    if (ns !== undefined && !ns.includes(t)) {
      ns.push(t);
    }
    if (nt !== undefined && !nt.includes(s)) {
      nt.push(s);
    }
  }
  const order = graph.nodes.map((_, i) => i);
  order.sort((ia, ib) => {
    const a = graph.nodes[ia];
    const b = graph.nodes[ib];
    if (a === undefined || b === undefined) {
      return 0;
    }
    if (a.degree !== b.degree) {
      return b.degree - a.degree;
    }
    const la = a.label.toLowerCase();
    const lb = b.label.toLowerCase();
    return la < lb ? -1 : la > lb ? 1 : 0;
  });
  return { graph, ends, neighbors, order };
}

export function position(model: Model, id: string): number | null {
  const at = model.graph.nodes.findIndex((n) => n.id === id);
  return at < 0 ? null : at;
}

export function build(index: NoteIndex, settings: GraphSettings, extra: Extra): Graph {
  const entities = [
    ...extra.files.map(([id, name]) => ({ type: "file", id, label: name })),
    ...index.notes.map((note, i) => ({ type: "note", id: note.id, label: note.title, tags: [...index.metadataAt(i).tags] })),
    ...extra.hnotes.map(([id, label]) => ({ type: "hnote", id, label })),
  ];
  const references: { sourceId: string; targetId?: string; target: string }[] = index.references().map((r) => (r.targetId === undefined ? { sourceId: r.sourceId, target: r.target } : { sourceId: r.sourceId, targetId: r.targetId, target: r.target }));
  if (extra.files.length > 0) {
    references.push(...noteAttachmentReferences(index.notes, extra.files.map(([id, , url]) => ({ id, url }))));
  }
  const built = buildGraph(entities, extra.links, references, settings);
  return {
    nodes: built.nodes.map((n) => ({ id: n.id, label: n.label, type: n.type, val: n.val, degree: n.degree, missing: n.missing === true, tags: n.tags === undefined ? null : [...n.tags], color: n.color ?? null })),
    links: built.links.map((l) => ({ source: l.source, target: l.target, directed: l.directed === true })),
  };
}

export type GraphEvent =
  | { t: "built"; generation: number; model: Model; xs: Float32Array; ys: Float32Array; changed: boolean; settled: boolean }
  | { t: "frame"; generation: number; xs: Float32Array; ys: Float32Array; settled: boolean };

export type GraphRequest = { t: "load"; generation: number; index: NoteIndex; settings: GraphSettings; reset: boolean; extra: Extra } | { t: "pause" };

export const STEPS_PER_FRAME = 8;
export const FRAME_MS = 33;
const SLICE_MS = 16;

export class GraphWorker {
  generation = 0;
  model: Model | null = null;
  sim: Sim | null = null;
  repel = 0;
  paused = false;

  running(): boolean {
    return !this.paused && this.sim !== null && !this.sim.settled();
  }

  private frame(): GraphEvent {
    const sim = this.sim;
    return { t: "frame", generation: this.generation, xs: sim === null ? new Float32Array(0) : sim.xs.slice(), ys: sim === null ? new Float32Array(0) : sim.ys.slice(), settled: sim === null || sim.settled() };
  }

  handle(request: GraphRequest): GraphEvent[] {
    if (request.t === "pause") {
      this.paused = true;
      return [];
    }
    this.generation = request.generation;
    this.paused = false;
    const model = modelOf(build(request.index, request.settings, request.extra));
    const old = this.model;
    const same = old !== null && old.graph.nodes.length === model.graph.nodes.length && JSON.stringify(old.ends) === JSON.stringify(model.ends) && old.graph.nodes.every((n, i) => n.id === model.graph.nodes[i]?.id);
    const repel = request.settings.repel;
    if (this.sim !== null && same) {
      if (repel !== this.repel) {
        this.sim.setRepel(repel);
        this.sim.reheat();
      } else if (request.reset) {
        this.sim.reheat();
      }
    } else {
      const before = new Map<string, [number, number]>();
      if (old !== null && this.sim !== null) {
        const sim = this.sim;
        old.graph.nodes.forEach((n, i) => before.set(n.id, [sim.xs[i] ?? 0, sim.ys[i] ?? 0]));
      }
      this.sim = new Sim(model.graph.nodes.length, model.ends, model.graph.nodes.map((n) => before.get(n.id) ?? null), repel);
    }
    this.repel = repel;
    this.model = model;
    const sim = this.sim;
    return [{ t: "built", generation: request.generation, model, xs: sim.xs.slice(), ys: sim.ys.slice(), changed: !same, settled: sim.settled() }];
  }

  advance(slice: boolean): GraphEvent | null {
    if (!this.running() || this.sim === null) {
      return null;
    }
    const began = performance.now();
    for (let step = 0; step < STEPS_PER_FRAME; step++) {
      if (this.sim.settled() || (step > 0 && slice && performance.now() - began >= SLICE_MS)) {
        break;
      }
      this.sim.step();
    }
    return this.frame();
  }

  settle(): GraphEvent | null {
    if (!this.running() || this.sim === null) {
      return null;
    }
    this.sim.settle(2 * SETTLE_STEPS);
    return this.frame();
  }
}

export function newest(batch: GraphRequest[]): GraphRequest[] {
  let last = -1;
  batch.forEach((r, i) => {
    if (r.t === "load") {
      last = i;
    }
  });
  return batch.filter((r, i) => r.t === "pause" || i === last);
}
