import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import ForceGraph2D, { type ForceGraphMethods, type NodeObject } from 'react-force-graph-2d'
import type { GraphLink, GraphNode, GraphProps } from '../types'
import { drawSymbol, symbolFor } from './symbols'
import { graphLabelFontSize } from '../degree'
import { cohesionStrength, createCohesionForce } from '../cohesion'

const DIM_OPACITY = 0.2
const REPEL_STRENGTH = -240

type FGNode = NodeObject<GraphNode>

/** id of either endpoint, whether the link still holds a string or a resolved node object. */
function endpointId(end: string | number | { id?: string | number } | undefined): string {
  if (end == null) return ''
  if (typeof end === 'object') return String(end.id ?? '')
  return String(end)
}

/**
 * The core web force-directed graph. Runs in any DOM environment: rendered
 * directly by the Electron/web wrapper (desktop v1).
 */
export function ForceGraph({
  nodes,
  links,
  searchQuery,
  onNodeClick,
  onNodeRightClick,
  width,
  height,
  display,
  resetToken,
}: GraphProps) {
  const fgRef = useRef<ForceGraphMethods<FGNode, GraphLink> | undefined>(undefined)
  const fitting = useRef({ pending: true, ticks: 0 })
  const previousNodes = useRef(new Map<string, FGNode>())
  const [hoverId, setHoverId] = useState<string | null>(null)

  // Adjacency built from the caller-supplied links (endpoints are ids here).
  const neighbors = useMemo(() => {
    const map = new Map<string, Set<string>>()
    const add = (a: string, b: string) => {
      if (!map.has(a)) map.set(a, new Set())
      map.get(a)!.add(b)
    }
    for (const l of links) {
      const s = endpointId(l.source)
      const t = endpointId(l.target)
      add(s, t)
      add(t, s)
    }
    return map
  }, [links])

  const query = searchQuery?.trim().toLowerCase() ?? ''

  // Node ids that should render at full opacity. Empty set + no active focus
  // means "no dimming" (everything full). Search overrides hover.
  const { highlighted, hasFocus } = useMemo(() => {
    if (query) {
      const set = new Set<string>()
      for (const n of nodes) {
        if (n.label.toLowerCase().includes(query)) set.add(n.id)
      }
      return { highlighted: set, hasFocus: true }
    }
    if (hoverId) {
      const set = new Set<string>([hoverId, ...(neighbors.get(hoverId) ?? [])])
      return { highlighted: set, hasFocus: true }
    }
    return { highlighted: new Set<string>(), hasFocus: false }
  }, [query, hoverId, nodes, neighbors])

  // The simulation mutates nodes and endpoints. Never mutate caller state.
  const graphData = useMemo(() => {
    const next = nodes.map(node => ({ ...previousNodes.current.get(node.id), ...node }))
    previousNodes.current = new Map(next.map(node => [node.id, node]))
    return { nodes: next, links: links.map(link => ({ ...link })) }
  }, [nodes, links])

  // Tune physics once the graph is mounted: strong many-body repel, a center
  // force so the graph does not drift off-canvas, and a gravity that balances
  // the repel so unlinked subgraphs settle beside the rest of the graph
  // instead of being pushed out of sight (see ../cohesion.ts).
  useEffect(() => {
    const fg = fgRef.current
    if (!fg) return
    const repel = display?.repel ?? -REPEL_STRENGTH
    fg.d3Force('charge')?.strength(-repel)
    fg.d3Force('center')?.strength(1)
    fg.d3Force('cohesion', createCohesionForce(cohesionStrength(repel)))
    fg.d3ReheatSimulation()
  }, [display?.repel])

  const fit = useCallback(() => {
    const graph = fgRef.current
    if (!graph || !graphData.nodes.length) return
    // Fit only after the simulation has positions and the canvas has its size.
    graph.zoomToFit(0, 55)
    graph.zoom(Math.min(graph.zoom(), 2.5), 0)
    fitting.current.pending = false
  }, [graphData])
  useEffect(() => { fitting.current = { pending: true, ticks: 0 }; fgRef.current?.d3ReheatSimulation() }, [graphData, resetToken, width, height])

  const nodeCanvasObject = useCallback(
    (node: FGNode, ctx: CanvasRenderingContext2D, globalScale: number) => {
      const notesGraph = display?.scope === 'notes'
      const { color, shape } = notesGraph ? { color: node.type === 'tag' ? '#a88bfa' : node.missing ? '#666666' : '#b3b3b3', shape: 'circle' as const } : symbolFor(node.type)
      const focused = !hasFocus || highlighted.has(node.id)
      const alpha = focused ? 1 : DIM_OPACITY
      const r = Math.max(2, Math.sqrt(Math.max(node.val, 1)) * (notesGraph ? 1.7 : 3)) * (display?.nodeSize ?? 1)
      const x = node.x ?? 0
      const y = node.y ?? 0

      ctx.save()
      ctx.globalAlpha = alpha
      ctx.fillStyle = node.id === hoverId ? '#a88bfa' : node.color ?? color
      drawSymbol(ctx, shape, x, y, r)

      // Label, sized inversely to zoom so it stays legible.
      const fontSize = (notesGraph ? 11 : graphLabelFontSize(node.degree ?? node.val - 1)) / globalScale
      ctx.font = `${fontSize}px sans-serif`
      ctx.fillStyle = '#bcbcbc'
      ctx.textAlign = 'center'
      ctx.textBaseline = 'top'
      if ((display?.labels ?? 1) > 0 && globalScale >= 0.25 / (display?.labels ?? 1)) ctx.fillText(node.label, x, y + r + fontSize * 0.3)
      ctx.restore()
    },
    [hasFocus, highlighted, hoverId, display?.nodeSize, display?.labels, display?.scope],
  )

  const linkColor = useCallback(
    (link: GraphLink) => {
      if (!hasFocus) return 'rgba(150,150,150,0.22)'
      const s = endpointId(link.source)
      const t = endpointId(link.target)
      const on = highlighted.has(s) && highlighted.has(t)
      return on ? 'rgba(168,139,250,0.65)' : `rgba(150,150,150,${DIM_OPACITY})`
    },
    [hasFocus, highlighted],
  )

  const handleHover = useCallback((node: FGNode | null) => {
    setHoverId(node ? node.id : null)
  }, [])

  const handleClick = useCallback(
    (node: FGNode) => {
      onNodeClick?.(node.id)
    },
    [onNodeClick],
  )

  const handleRightClick = useCallback(
    (node: FGNode, event: MouseEvent) => {
      onNodeRightClick?.(node.id, event)
    },
    [onNodeRightClick],
  )

  const handleDragEnd = useCallback((node: FGNode) => {
    // Return the node to the force simulation after dragging, as in Obsidian.
    node.fx = undefined
    node.fy = undefined
    fgRef.current?.d3ReheatSimulation()
  }, [])

  return (
    <ForceGraph2D
      ref={fgRef}
      graphData={graphData}
      width={width}
      height={height}
      nodeRelSize={4}
      nodeCanvasObject={nodeCanvasObject}
      linkColor={linkColor}
      onNodeHover={handleHover}
      onNodeClick={handleClick}
      // Only register a handler when asked: registering any suppresses the browser's own menu.
      onNodeRightClick={onNodeRightClick ? handleRightClick : undefined}
      onNodeDragEnd={handleDragEnd}
      onEngineTick={() => { if (fitting.current.pending && ++fitting.current.ticks >= 8) fit() }}
      onEngineStop={() => { if (fitting.current.pending) fit() }}
      backgroundColor="#1e1e1e"
      linkWidth={display?.linkWidth ?? 1.5}
      linkDirectionalArrowLength={(link) => display?.arrows && link.directed ? 5 : 0}
      nodePointerAreaPaint={(node, color, ctx) => {
        ctx.fillStyle = color
        ctx.beginPath()
        ctx.arc(node.x ?? 0, node.y ?? 0, Math.max(9, Math.sqrt(node.val) * 4), 0, Math.PI * 2)
        ctx.fill()
      }}
    />
  )
}
