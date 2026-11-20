import { expect, test } from "bun:test";
import { z } from "zod";
import { buildGraph, DEFAULT_GRAPH_SETTINGS, normalizeGraphSettings } from "../../../shared/graph/src/model";
import { expected } from "../golden/load";
import { DEFAULT_SYMBOL, NODE_SYMBOLS, symbolFor } from "../../src/app/graph/canvas";

const Build = z.object({
  name: z.string(),
  entities: z.array(z.object({ type: z.string(), id: z.string(), label: z.string(), tags: z.array(z.string()).optional() })),
  relationships: z.array(z.object({ entityAType: z.string(), entityAId: z.string(), entityBType: z.string(), entityBId: z.string() })),
  references: z.array(z.object({ sourceId: z.string(), target: z.string(), targetId: z.string().optional(), ambiguous: z.boolean().optional() })),
  settings: z.record(z.string(), z.unknown()),
  nodes: z.array(z.unknown()),
  links: z.array(z.unknown()),
});
const Golden = z.object({ build: z.array(Build), defaults: z.unknown() });
const golden = expected("graph", Golden);

test("the shared graph model still builds what the golden file holds", () => {
  expect(JSON.parse(JSON.stringify(DEFAULT_GRAPH_SETTINGS))).toEqual(golden.defaults);
  expect(golden.build.length).toBeGreaterThan(40);
  for (const c of golden.build) {
    const settings = normalizeGraphSettings({ ...DEFAULT_GRAPH_SETTINGS, ...c.settings });
    const built = buildGraph(c.entities, c.relationships, c.references, { ...settings, ...c.settings, groups: settings.groups });
    const nodes = built.nodes.map((n) => ({ ...n, color: n.color ?? null, missing: n.missing === true, tags: n.tags ?? null }));
    expect(JSON.parse(JSON.stringify(nodes))).toEqual(c.nodes);
    expect(JSON.parse(JSON.stringify(built.links.map((l) => ({ ...l, directed: l.directed === true }))))).toEqual(c.links);
  }
});

test("the node symbols are the shared graph's", () => {
  const table = z.object({ symbolTable: z.object({ registry: z.unknown(), fallback: z.unknown() }), symbols: z.array(z.object({ type: z.string(), symbol: z.unknown() })) }).parse(expected("graph", z.unknown()));
  expect(z.unknown().parse(NODE_SYMBOLS)).toEqual(table.symbolTable.registry);
  expect(z.unknown().parse(DEFAULT_SYMBOL)).toEqual(table.symbolTable.fallback);
  for (const s of table.symbols) {
    expect(z.unknown().parse(symbolFor(s.type))).toEqual(s.symbol);
  }
});
