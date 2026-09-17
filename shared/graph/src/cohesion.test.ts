import { describe, expect, it } from 'vitest'
import { COHESION_PER_REPEL, cohesionStrength, createCohesionForce, type CohesionForce, type CohesionNode } from './cohesion'

describe('cohesionStrength', () => {
  it('follows the repel strength so the balance holds at every slider position', () => {
    expect(cohesionStrength(240)).toBeCloseTo(240 * COHESION_PER_REPEL)
    expect(cohesionStrength(800)).toBeCloseTo(800 * COHESION_PER_REPEL)
    expect(cohesionStrength(800) / cohesionStrength(20)).toBeCloseTo(40)
  })

  it('is inert for a missing or nonsensical repel', () => {
    expect(cohesionStrength(0)).toBe(0)
    expect(cohesionStrength(-240)).toBe(0)
    expect(cohesionStrength(Number.NaN)).toBe(0)
  })
})

describe('createCohesionForce', () => {
  it('pulls every node toward the origin in proportion to its distance', () => {
    const near: CohesionNode = { x: 10, y: 0, vx: 0, vy: 0 }
    const far: CohesionNode = { x: 100, y: -50, vx: 0, vy: 0 }
    const force = createCohesionForce(0.1)
    force.initialize([near, far])

    force(1)

    expect(near.vx).toBeCloseTo(-1)
    expect(near.vy).toBeCloseTo(0)
    expect(far.vx).toBeCloseTo(-10)
    expect(far.vy).toBeCloseTo(5)
  })

  it('scales with alpha and leaves a node already at the origin alone', () => {
    const drifting: CohesionNode = { x: 100, y: 100, vx: 0, vy: 0 }
    const centered: CohesionNode = { x: 0, y: 0, vx: 0, vy: 0 }
    const force = createCohesionForce(0.1)
    force.initialize([drifting, centered])

    force(0.5)

    expect(drifting.vx).toBeCloseTo(-5)
    expect(centered.vx).toBe(0)
    expect(centered.vy).toBe(0)
  })

  it('does nothing without a strength, and survives a node with no position yet', () => {
    const node: CohesionNode = { x: 100, y: 100, vx: 3, vy: 4 }
    const inert = createCohesionForce(0)
    inert.initialize([node])
    inert(1)
    expect(node.vx).toBe(3)
    expect(node.vy).toBe(4)

    const fresh: CohesionNode = {}
    const force = createCohesionForce(0.1)
    force.initialize([fresh])
    expect(() => force(1)).not.toThrow()
    expect(fresh.vx).toBeUndefined()
  })
})

/**
 * WAB-237: two subgraphs that share no link only ever repel each other, so
 * without the cohesion force they drift hundreds of units apart and the graph
 * has to be zoomed out until every group is a speck. This runs the same
 * integration d3-force does — many-body repel (velocity increment
 * `delta * strength * alpha / distanceSquared`), a link spring, the centering
 * translation, velocity decay — over two unlinked 5-node chains.
 */
const REPEL = 240
const LINK_DISTANCE = 30
const CHAIN = 5

type Placed = { x: number; y: number; vx: number; vy: number }

function makeChains(): Placed[] {
  const nodes: Placed[] = []
  for (let chain = 0; chain < 2; chain++) {
    for (let i = 0; i < CHAIN; i++) nodes.push({ x: (chain ? 30 : -30) + i * 4, y: i * 4 - 8, vx: 0, vy: 0 })
  }
  return nodes
}

function settle(nodes: Placed[], cohesion: CohesionForce | null) {
  cohesion?.initialize(nodes)
  let alpha = 1
  for (let tick = 0; tick < 400; tick++) {
    alpha -= alpha * 0.0228
    for (let i = 0; i < nodes.length; i++) {
      for (let j = i + 1; j < nodes.length; j++) {
        const a = nodes[i], b = nodes[j]
        const dx = b.x - a.x, dy = b.y - a.y
        const w = (REPEL * alpha) / (dx * dx + dy * dy || 1e-6)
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
        const distance = Math.hypot(dx, dy) || 1e-6
        const w = ((distance - LINK_DISTANCE) / distance) * alpha * 0.5
        b.vx -= dx * w
        b.vy -= dy * w
        a.vx += dx * w
        a.vy += dy * w
      }
    }
    cohesion?.(alpha)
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
  const centroid = (chain: number) => {
    const part = nodes.slice(chain * CHAIN, chain * CHAIN + CHAIN)
    return { x: part.reduce((sum, n) => sum + n.x, 0) / CHAIN, y: part.reduce((sum, n) => sum + n.y, 0) / CHAIN }
  }
  const first = centroid(0), second = centroid(1)
  const lengths: number[] = []
  for (const chain of [0, 1]) {
    for (let i = 1; i < CHAIN; i++) {
      const from = nodes[chain * CHAIN + i - 1], to = nodes[chain * CHAIN + i]
      lengths.push(Math.hypot(to.x - from.x, to.y - from.y))
    }
  }
  return {
    apart: Math.hypot(first.x - second.x, first.y - second.y),
    linkLength: lengths.reduce((sum, value) => sum + value, 0) / lengths.length,
  }
}

describe('disconnected subgraphs', () => {
  const loose = settle(makeChains(), null)
  const held = settle(makeChains(), createCohesionForce(cohesionStrength(REPEL)))

  it('drift far apart with nothing but repel and the centering translation', () => {
    expect(loose.apart).toBeGreaterThan(400)
  })

  it('settle within a few link lengths of each other once cohesion is applied', () => {
    expect(held.apart).toBeLessThan(200)
    expect(held.apart).toBeLessThan(loose.apart / 3)
  })

  it('keep their own spacing: cohesion moves groups, it does not crush them', () => {
    expect(held.linkLength).toBeGreaterThan(LINK_DISTANCE)
    expect(held.linkLength).toBeGreaterThan(loose.linkLength * 0.7)
  })
})
