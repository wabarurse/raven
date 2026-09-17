// Keeps disconnected subgraphs near one another (WAB-237).
//
// d3-force's `center` force only *translates* the layout so its centroid sits
// on the origin; it applies no attraction. Nothing else in the simulation acts
// between two components that share no link, so the many-body repel pushes
// them apart on every tick until alpha decays. A few unlinked pairs end up a
// thousand units from the main cluster, `zoomToFit` then has to cover all that
// empty space, and every group renders as a speck.
//
// A weak gravity toward the origin balances the repel: the pull grows with a
// node's distance, so it barely affects neighbours inside a cluster (the link
// and repel forces still set that spacing) but keeps growing for anything
// drifting off, which settles each component just outside the others.
//
// Pure and platform-agnostic: the desktop renderer and the mobile WebView
// bundle hand it to the same d3 simulation.

/** The part of a d3-force simulation node this force reads and writes. */
export type CohesionNode = { x?: number; y?: number; vx?: number; vy?: number }

/** A d3-force compatible force: invoked with the simulation's alpha each tick. */
export type CohesionForce = ((alpha: number) => void) & {
  initialize: (nodes: CohesionNode[]) => void
}

/**
 * Gravity per unit of repel strength. The repel is user-tunable (20…800), and
 * the distance between components is set by the ratio of the two forces, so
 * gravity follows the repel: the Repulsion slider then spreads nodes out
 * instead of flinging unlinked groups off-canvas. 1/2400 leaves a graph of a
 * few hundred nodes about one cluster-radius of space between components.
 */
export const COHESION_PER_REPEL = 1 / 2400

/** Gravity strength that balances a given many-body repel strength (magnitude). */
export function cohesionStrength(repel: number): number {
  return Number.isFinite(repel) && repel > 0 ? repel * COHESION_PER_REPEL : 0
}

/**
 * Gravity toward the origin, which is where the `center` force parks the
 * layout's centroid. Equivalent to d3's `forceX(0)` + `forceY(0)`, without
 * taking a d3 dependency into shared code.
 */
export function createCohesionForce(strength: number): CohesionForce {
  let nodes: CohesionNode[] = []
  const force = (alpha: number) => {
    const k = strength * alpha
    if (!Number.isFinite(k) || k === 0) return
    for (const node of nodes) {
      const x = node.x ?? 0
      const y = node.y ?? 0
      if (x) node.vx = (node.vx ?? 0) - x * k
      if (y) node.vy = (node.vy ?? 0) - y * k
    }
  }
  // d3 calls this whenever the force is registered or the node array changes.
  force.initialize = (next: CohesionNode[]) => { nodes = next ?? [] }
  return force
}
