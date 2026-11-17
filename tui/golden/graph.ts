// shared/graph/src/{model,degree,cohesion,core/symbols}.ts — notes + links + settings → nodes,
// links and colours; the force: positions → velocities. Numbers JSON cannot carry are written
// as the strings "NaN" / "Infinity" / "-Infinity" in the cases.
import { COHESION_PER_REPEL, cohesionStrength, createCohesionForce, type CohesionNode } from '../../shared/graph/src/cohesion'
import { DEFAULT_SYMBOL, NODE_SYMBOLS, symbolFor } from '../../shared/graph/src/core/symbols'
import { compareByDegree, degreeFor, entityDegrees, entityKey, graphLabelFontSize, type EntityLink, type EntityRef } from '../../shared/graph/src/degree'
import { DEFAULT_GRAPH_SETTINGS, buildGraph, normalizeGraphSettings, parseGraphViews, type GraphEntity, type GraphSettings, type NoteGraphReference } from '../../shared/graph/src/model'

type Num = number | 'NaN' | 'Infinity' | '-Infinity'
type Cases = {
  degree: { links: EntityLink[]; probe: EntityRef[]; sort: EntityRef[] }[]
  fontSizes: number[]
  strength: Num[]
  force: { strength: Num; alpha: Num; nodes: CohesionNode[] }[]
  settle: { repel: number; cohesion: boolean }[]
  symbols: string[]
  normalize: unknown[]
  views: (string | null)[]
  build: { name: string; entities: GraphEntity[]; relationships: EntityLink[]; references: NoteGraphReference[]; settings: Partial<GraphSettings> }[]
}

const num = (n: Num): number => (typeof n === 'number' ? n : Number(n))

// The integration of cohesion.test.ts (`settle`): many-body repel, a link spring, the centering
// translation and velocity decay over two unlinked 5-node chains. Distances use Math.sqrt so
// the Rust test, doing the same arithmetic in the same order, lands on the same bits.
const LINK_DISTANCE = 30
const CHAIN = 5
function settle(repel: number, cohesion: boolean): unknown {
  type Placed = { x: number; y: number; vx: number; vy: number }
  const nodes: Placed[] = []
  for (let chain = 0; chain < 2; chain++) for (let i = 0; i < CHAIN; i++) nodes.push({ x: (chain ? 30 : -30) + i * 4, y: i * 4 - 8, vx: 0, vy: 0 })
  const force = cohesion ? createCohesionForce(cohesionStrength(repel)) : null
  force?.initialize(nodes)
  let alpha = 1
  for (let tick = 0; tick < 400; tick++) {
    alpha -= alpha * 0.0228
    for (let i = 0; i < nodes.length; i++) {
      for (let j = i + 1; j < nodes.length; j++) {
        const a = nodes[i], b = nodes[j]
        const dx = b.x - a.x, dy = b.y - a.y
        const w = (repel * alpha) / (dx * dx + dy * dy || 1e-6)
        a.vx -= dx * w
        a.vy -= dy * w
        b.vx += dx * w
        b.vy += dy * w
      }
    }
    for (const chain of [0, 1]) {
      for (let i = 1; i < CHAIN; i++) {
        const a = nodes[chain * CHAIN + i - 1], b = nodes[chain * CHAIN + i]
        const dx = b.x - a.x, dy = b.y - a.y
        const distance = Math.sqrt(dx * dx + dy * dy) || 1e-6
        const w = ((distance - LINK_DISTANCE) / distance) * alpha * 0.5
        b.vx -= dx * w
        b.vy -= dy * w
        a.vx += dx * w
        a.vy += dy * w
      }
    }
    force?.(alpha)
    let sx = 0, sy = 0
    for (const node of nodes) { sx += node.x; sy += node.y }
    sx /= nodes.length
    sy /= nodes.length
    for (const node of nodes) {
      node.vx *= 0.6
      node.vy *= 0.6
      node.x += node.vx - sx
      node.y += node.vy - sy
    }
  }
  return { repel, cohesion, nodes }
}

export function graph(cases: Cases): unknown {
  return {
    cohesionPerRepel: COHESION_PER_REPEL,
    defaults: DEFAULT_GRAPH_SETTINGS,
    symbolTable: { registry: NODE_SYMBOLS, fallback: DEFAULT_SYMBOL },
    symbols: cases.symbols.map(type => ({ type, symbol: symbolFor(type) })),
    degree: cases.degree.map(({ links, probe, sort }) => {
      const degrees = entityDegrees(links)
      return {
        links,
        degrees: Object.fromEntries([...degrees.entries()].sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))),
        probe: probe.map(ref => ({ ...ref, key: entityKey(ref.type, ref.id), degree: degreeFor(degrees, ref.type, ref.id) })),
        sort,
        sorted: [...sort].sort((a, b) => compareByDegree(degrees, a, b)),
      }
    }),
    fontSizes: cases.fontSizes.map(degree => ({ degree, size: graphLabelFontSize(degree) })),
    strength: cases.strength.map(repel => ({ repel, strength: cohesionStrength(num(repel)) })),
    force: cases.force.map(({ strength, alpha, nodes }) => {
      const moved = nodes.map(node => ({ ...node }))
      const force = createCohesionForce(num(strength))
      force.initialize(moved)
      force(num(alpha))
      return { strength, alpha, nodes: nodes.map(n => ({ x: n.x ?? null, y: n.y ?? null, vx: n.vx ?? null, vy: n.vy ?? null })), result: moved.map(n => ({ vx: n.vx ?? null, vy: n.vy ?? null })) }
    }),
    settle: cases.settle.map(({ repel, cohesion }) => settle(repel, cohesion)),
    normalize: cases.normalize.map(value => ({ value, result: normalizeGraphSettings(value) })),
    views: cases.views.map(raw => ({ raw, result: parseGraphViews(raw) })),
    build: cases.build.map(({ name, entities, relationships, references, settings }) => {
      const full = { ...DEFAULT_GRAPH_SETTINGS, ...settings }
      const before = JSON.stringify({ entities, relationships, references, full })
      const result = buildGraph(entities, relationships, references, full)
      if (JSON.stringify({ entities, relationships, references, full }) !== before) throw new Error(`graph: ${name} mutated its inputs`)
      return {
        name, entities, relationships, references, settings: full,
        nodes: result.nodes.map(n => ({ id: n.id, label: n.label, type: n.type, val: n.val, degree: n.degree, missing: n.missing ?? false, tags: n.tags ?? null, color: n.color ?? null })),
        links: result.links.map(l => ({ source: l.source, target: l.target, directed: l.directed ?? false })),
      }
    }),
  }
}
