import type { NodeType } from '../types'

export type NodeShape = 'circle' | 'square' | 'diamond' | 'triangle'

export interface NodeSymbol {
  color: string
  shape: NodeShape
}

// Registry mapping a node `type` to how it is drawn. Adding a new entity type
// (event, task, habit, …) is a single entry here — no changes to the renderer.
export const NODE_SYMBOLS: Record<string, NodeSymbol> = {
  note: { color: '#6ea8fe', shape: 'circle' },
  hnote: { color: '#f7a072', shape: 'diamond' },
}

// Fallback for unknown/future types so the graph never fails to draw a node.
export const DEFAULT_SYMBOL: NodeSymbol = { color: '#9aa0a6', shape: 'circle' }

export function symbolFor(type: NodeType): NodeSymbol {
  return NODE_SYMBOLS[type] ?? DEFAULT_SYMBOL
}

/** Draw a node's symbol centered at (x, y) with the given radius on a 2D canvas. */
export function drawSymbol(
  ctx: CanvasRenderingContext2D,
  shape: NodeShape,
  x: number,
  y: number,
  r: number,
): void {
  ctx.beginPath()
  switch (shape) {
    case 'square':
      ctx.rect(x - r, y - r, r * 2, r * 2)
      break
    case 'diamond':
      ctx.moveTo(x, y - r)
      ctx.lineTo(x + r, y)
      ctx.lineTo(x, y + r)
      ctx.lineTo(x - r, y)
      ctx.closePath()
      break
    case 'triangle':
      ctx.moveTo(x, y - r)
      ctx.lineTo(x + r, y + r)
      ctx.lineTo(x - r, y + r)
      ctx.closePath()
      break
    case 'circle':
    default:
      ctx.arc(x, y, r, 0, 2 * Math.PI)
      break
  }
  ctx.fill()
}
