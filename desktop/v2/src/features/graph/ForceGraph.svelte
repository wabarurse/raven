<script lang="ts">
  // The force-directed graph on `force-graph` — the canvas engine under v1's
  // react-force-graph-2d — with the same physics (charge from the repel
  // setting, a centre force, cohesion so unlinked islands stay in view), hover
  // and search dimming, fit-on-settle and drag-release. Port of
  // shared/graph/src/core/ForceGraph.tsx, drawn in the sheet's grays: node
  // kinds differ by shape, not hue.
  import ForceGraphEngine, { type NodeObject } from 'force-graph'
  import { onMount, untrack } from 'svelte'
  import { drawSymbol, type NodeShape } from '@graph/core/symbols'
  import { graphLabelFontSize } from '@graph/degree'
  import { cohesionStrength, createCohesionForce } from '@graph/cohesion'
  import type { GraphLink, GraphNode, GraphProps } from '@graph/types'

  let { nodes, links, searchQuery, onNodeClick, display, resetToken }: Omit<GraphProps, 'width' | 'height'> = $props()

  type FGNode = NodeObject & GraphNode
  const DIM_OPACITY = 0.2
  const REPEL_STRENGTH = -240
  const SHAPES: Record<string, { color: string; shape: NodeShape }> = {
    note: { color: '#c4c4c4', shape: 'circle' },
    hnote: { color: '#9a9a9a', shape: 'diamond' },
    file: { color: '#8a8a8a', shape: 'square' },
    tag: { color: '#7a7a7a', shape: 'triangle' },
  }

  let container: HTMLDivElement | undefined = $state()
  let graph: ForceGraphEngine<FGNode, GraphLink> | undefined
  let hoverId = $state<string | null>(null)
  let previous = new Map<string, FGNode>()
  let fitting = { pending: true, ticks: 0 }

  function endpointId(end: unknown): string {
    if (end == null) return ''
    if (typeof end === 'object') return String((end as { id?: string }).id ?? '')
    return String(end)
  }

  const neighbors = $derived.by(() => {
    const map = new Map<string, Set<string>>()
    const add = (a: string, b: string) => { if (!map.has(a)) map.set(a, new Set()); map.get(a)!.add(b) }
    for (const l of links) { const s = endpointId(l.source), t = endpointId(l.target); add(s, t); add(t, s) }
    return map
  })
  const query = $derived(searchQuery?.trim().toLowerCase() ?? '')
  // Search overrides hover; an empty set without focus means "no dimming".
  const focus = $derived.by(() => {
    if (query) return { highlighted: new Set(nodes.filter((n) => n.label.toLowerCase().includes(query)).map((n) => n.id)), hasFocus: true }
    if (hoverId) return { highlighted: new Set([hoverId, ...(neighbors.get(hoverId) ?? [])]), hasFocus: true }
    return { highlighted: new Set<string>(), hasFocus: false }
  })

  function fit() {
    if (!graph || !graph.graphData().nodes.length) return
    // Fit only after the simulation has positions and the canvas has its size.
    graph.zoomToFit(0, 55)
    graph.zoom(Math.min(graph.zoom(), 2.5), 0)
    fitting.pending = false
  }

  onMount(() => {
    const engine = new ForceGraphEngine<FGNode, GraphLink>(container!)
      .backgroundColor('#141414')
      .nodeRelSize(4)
      .onNodeHover((node) => (hoverId = node ? node.id : null))
      .onNodeClick((node) => onNodeClick?.(node.id))
      // Return the node to the simulation after dragging, as in Obsidian.
      .onNodeDragEnd((node) => { node.fx = undefined; node.fy = undefined; engine.d3ReheatSimulation() })
      .onEngineTick(() => { if (fitting.pending && ++fitting.ticks >= 8) fit() })
      .onEngineStop(() => { if (fitting.pending) fit() })
      .nodePointerAreaPaint((node, color, ctx) => {
        ctx.fillStyle = color
        ctx.beginPath()
        ctx.arc(node.x ?? 0, node.y ?? 0, Math.max(9, Math.sqrt(node.val) * 4), 0, Math.PI * 2)
        ctx.fill()
      })
    graph = engine
    const observer = new ResizeObserver(([entry]) => {
      engine.width(entry.contentRect.width).height(entry.contentRect.height)
      fitting = { pending: true, ticks: 0 }
      engine.d3ReheatSimulation()
    })
    observer.observe(container!)
    return () => { observer.disconnect(); engine._destructor(); graph = undefined }
  })

  // Data: the simulation mutates nodes/links, so hand it copies that keep
  // each node's last position across updates. Refit on new data or a reset.
  $effect(() => {
    const next = nodes.map((node) => ({ ...previous.get(node.id), ...node }) as FGNode)
    const nextLinks = links.map((link) => ({ ...link }))
    void resetToken
    untrack(() => {
      previous = new Map(next.map((node) => [node.id, node]))
      fitting = { pending: true, ticks: 0 }
      graph?.graphData({ nodes: next, links: nextLinks })
      graph?.d3ReheatSimulation()
    })
  })

  // Physics: strong many-body repel, a centre force, cohesion balancing it.
  $effect(() => {
    const repel = display?.repel ?? -REPEL_STRENGTH
    untrack(() => {
      if (!graph) return
      ;(graph.d3Force('charge') as unknown as { strength: (v: number) => void } | undefined)?.strength(-repel)
      ;(graph.d3Force('center') as unknown as { strength: (v: number) => void } | undefined)?.strength(1)
      graph.d3Force('cohesion', createCohesionForce(cohesionStrength(repel)) as never)
      graph.d3ReheatSimulation()
    })
  })

  // Paint: re-registered whenever focus or display settings change.
  $effect(() => {
    const { highlighted, hasFocus } = focus
    const hovered = hoverId
    const notesGraph = display?.scope === 'notes'
    const nodeSize = display?.nodeSize ?? 1
    const labels = display?.labels ?? 1
    const linkWidth = display?.linkWidth ?? 1.5
    const arrows = !!display?.arrows
    untrack(() => {
      graph
        ?.nodeCanvasObject((node, ctx, globalScale) => {
          const kind = notesGraph ? (node.type === 'tag' ? SHAPES.tag : { color: node.missing ? '#5a5a5a' : '#c4c4c4', shape: 'circle' as const }) : SHAPES[node.type] ?? SHAPES.note
          const r = Math.max(2, Math.sqrt(Math.max(node.val, 1)) * (notesGraph ? 1.7 : 3)) * nodeSize
          const x = node.x ?? 0, y = node.y ?? 0
          ctx.save()
          ctx.globalAlpha = !hasFocus || highlighted.has(node.id) ? 1 : DIM_OPACITY
          ctx.fillStyle = node.id === hovered ? '#ffffff' : node.color ?? kind.color
          drawSymbol(ctx, kind.shape, x, y, r)
          // Label, sized inversely to zoom so it stays legible.
          const fontSize = (notesGraph ? 11 : graphLabelFontSize(node.degree ?? node.val - 1)) / globalScale
          ctx.font = `${fontSize}px 'Geist Mono', monospace`
          ctx.fillStyle = '#b4b4b4'
          ctx.textAlign = 'center'
          ctx.textBaseline = 'top'
          if (labels > 0 && globalScale >= 0.25 / labels) ctx.fillText(node.label, x, y + r + fontSize * 0.3)
          ctx.restore()
        })
        .linkColor((link) => {
          if (!hasFocus) return 'rgba(150,150,150,0.22)'
          const on = highlighted.has(endpointId(link.source)) && highlighted.has(endpointId(link.target))
          return on ? 'rgba(220,220,220,0.65)' : `rgba(150,150,150,${DIM_OPACITY})`
        })
        .linkWidth(linkWidth)
        .linkDirectionalArrowLength((link) => (arrows && link.directed ? 5 : 0))
    })
  })
</script>

<div bind:this={container} class="graph-host"></div>
