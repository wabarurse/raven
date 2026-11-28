// The layout the desktop's graph settles into: d3-force-3d's simulation with the forces
// force-graph registers (link, charge, centre) plus shared/graph/src/cohesion.ts, configured as
// the deleted Svelte UI's src/features/graph/ForceGraph.svelte does (charge `-repel`, centre strength 1,
// cohesion `repel / 2400`). raven-tui's simulation (crates/raven-tui/src/graph/sim.rs) steps the
// same forces over flat f32 arrays and is tested against what this writes.
//
// `theta: 0` turns d3's Barnes–Hut approximation off, so both sides sum every pair and the
// positions can be compared number by number. With the default theta the two quadtrees cut
// space differently; those cases compare the shape of the settled layout instead.
// @ts-expect-error d3-force-3d ships no types; force-graph is its only other user.
import { forceCenter, forceLink, forceManyBody, forceSimulation } from 'd3-force-3d'
import { cohesionStrength, createCohesionForce } from '../../shared/graph/src/cohesion'

type Case = { name: string; nodes: number; links: [number, number][]; repel: number; theta: number; ticks: number[] }
type Placed = { index: number; x: number; y: number; vx: number; vy: number }

// force-graph's defaults (canvas-force-graph.js): d3AlphaDecay 0.0228, d3VelocityDecay 0.4.
const ALPHA_DECAY = 0.0228
const VELOCITY_DECAY = 0.4

function shape(nodes: Placed[], links: [number, number][]): unknown {
  let radius = 0, spread = 0
  for (const node of nodes) {
    const r = Math.hypot(node.x, node.y)
    radius = Math.max(radius, r)
    spread += r * r
  }
  let length = 0
  for (const [a, b] of links) length += Math.hypot(nodes[a].x - nodes[b].x, nodes[a].y - nodes[b].y)
  return { radius, gyration: Math.sqrt(spread / nodes.length), linkLength: links.length ? length / links.length : 0 }
}

function run({ name, nodes: count, links, repel, theta, ticks }: Case): unknown {
  const nodes: Placed[] = Array.from({ length: count }, () => ({}) as Placed)
  const simulation = forceSimulation(nodes, 2)
    .force('link', forceLink(links.map(([source, target]) => ({ source, target }))))
    .force('charge', forceManyBody().strength(-repel).theta(theta))
    .force('center', forceCenter().strength(1))
    .force('cohesion', createCohesionForce(cohesionStrength(repel)))
    .alphaDecay(ALPHA_DECAY)
    .velocityDecay(VELOCITY_DECAY)
    .alphaMin(0)
    .stop()
  const start = nodes.map(node => [node.x, node.y])
  const frames = []
  let done = 0
  for (const tick of ticks) {
    simulation.tick(tick - done)
    done = tick
    frames.push({
      tick,
      alpha: simulation.alpha(),
      positions: theta === 0 ? nodes.map(node => [node.x, node.y]) : null,
      shape: shape(nodes, links),
    })
  }
  return { name, nodes: count, links, repel, theta, start, frames }
}

export function graphSim(cases: Case[]): unknown {
  return { alphaDecay: ALPHA_DECAY, velocityDecay: VELOCITY_DECAY, cases: cases.map(run) }
}
