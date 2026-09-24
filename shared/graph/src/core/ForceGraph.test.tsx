import { act, createElement } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { CohesionForce, CohesionNode } from '../cohesion'
import type { GraphProps } from '../types'
import { ForceGraph } from './ForceGraph'

// react-force-graph-2d needs a real canvas, which jsdom has no 2d context for.
// Stand in for it with a component that exposes the same simulation handles,
// so the test can read back the forces ForceGraph registers.
const simulation = vi.hoisted(() => ({
  charge: { strength: 0 },
  center: { strength: 0 },
  forces: new Map<string, unknown>(),
  reheats: 0,
  // The props the last render handed to the (mocked) engine component.
  props: {} as Record<string, unknown>,
}))

vi.mock('react-force-graph-2d', async () => {
  const { forwardRef, useImperativeHandle } = await import('react')
  const methods = {
    d3Force(name: string, force?: unknown) {
      if (force === undefined) {
        if (name === 'charge') return { strength: (value: number) => { simulation.charge.strength = value } }
        if (name === 'center') return { strength: (value: number) => { simulation.center.strength = value } }
        return simulation.forces.get(name)
      }
      simulation.forces.set(name, force)
      return methods
    },
    d3ReheatSimulation() { simulation.reheats += 1; return methods },
    zoomToFit() { return methods },
    zoom: () => 1,
  }
  return { default: forwardRef<typeof methods, Record<string, unknown>>((props, ref) => { simulation.props = props; useImperativeHandle(ref, () => methods); return null }) }
})

describe('ForceGraph physics', () => {
  let container: HTMLDivElement
  let root: Root

  async function render(repel: number, extra: Partial<GraphProps> = {}) {
    await act(async () => {
      root.render(createElement(ForceGraph, {
        nodes: [
          { id: 'note:a', label: 'A', type: 'note', val: 2 },
          { id: 'note:b', label: 'B', type: 'note', val: 2 },
          { id: 'note:c', label: 'C', type: 'note', val: 2 },
        ],
        links: [{ source: 'note:a', target: 'note:b' }],
        display: { arrows: false, labels: 1, nodeSize: 1, linkWidth: 1.5, repel },
        width: 800,
        height: 600,
        ...extra,
      }))
    })
  }

  beforeEach(() => {
    simulation.forces.clear()
    simulation.charge.strength = 0
    simulation.center.strength = 0
    simulation.reheats = 0
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
  })

  afterEach(() => {
    act(() => root.unmount())
    container.remove()
  })

  it('registers a cohesion force alongside the repel so unlinked groups stay in view', async () => {
    await render(240)

    expect(simulation.charge.strength).toBe(-240)
    const cohesion = simulation.forces.get('cohesion') as CohesionForce | undefined
    expect(cohesion).toBeTypeOf('function')

    const drifted: CohesionNode = { x: 900, y: -600, vx: 0, vy: 0 }
    cohesion!.initialize([drifted])
    cohesion!(1)
    // Pulled back toward the origin, where the center force parks the layout.
    expect(drifted.vx!).toBeLessThan(0)
    expect(drifted.vy!).toBeGreaterThan(0)
  })

  it('scales cohesion with the repulsion setting, so a stronger repel cannot fling groups off-canvas', async () => {
    const pull = async (repel: number) => {
      await render(repel)
      const node: CohesionNode = { x: 1000, y: 0, vx: 0, vy: 0 }
      const cohesion = simulation.forces.get('cohesion') as CohesionForce
      cohesion.initialize([node])
      cohesion(1)
      return Math.abs(node.vx!)
    }

    const gentle = await pull(20)
    const strong = await pull(800)

    expect(gentle).toBeGreaterThan(0)
    expect(strong / gentle).toBeCloseTo(40, 1)
  })

  // WAB-251: a right-click on a node reaches the caller with the node id, and
  // registering the engine handler only when asked keeps the browser's own
  // context menu for graphs that offer no node menu.
  it('forwards a node right-click with its id, only when a handler is given', async () => {
    await render(240)
    expect(simulation.props.onNodeRightClick).toBeUndefined()

    const onNodeRightClick = vi.fn()
    await render(240, { onNodeRightClick })
    const handler = simulation.props.onNodeRightClick as (node: { id: string }, event: MouseEvent) => void
    expect(handler).toBeTypeOf('function')

    const event = new MouseEvent('contextmenu', { clientX: 40, clientY: 50 })
    handler({ id: 'note:b' }, event)
    expect(onNodeRightClick).toHaveBeenCalledWith('note:b', event)
  })
})
