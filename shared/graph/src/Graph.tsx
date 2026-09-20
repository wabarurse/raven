// Electron / web wrapper: the DOM can host react-force-graph-2d directly, so we
// just render the shared core. (desktop/v2 and mobile draw the same core in
// Svelte: shared/ui/src/features/graph/ForceGraph.svelte.)
import { ForceGraph } from './core/ForceGraph'
import type { GraphProps } from './types'
import { useEffect, useRef, useState } from 'react'

export function Graph(props: GraphProps) {
  const container = useRef<HTMLDivElement>(null)
  const [size, setSize] = useState({ width: 0, height: 0 })
  useEffect(() => {
    const node = container.current
    if (!node) return
    const observer = new ResizeObserver(([entry]) => setSize({ width: entry.contentRect.width, height: entry.contentRect.height }))
    observer.observe(node)
    return () => observer.disconnect()
  }, [])
  return <div ref={container} style={{ height: '100%', width: '100%', minHeight: 0 }}>
    {size.width > 0 && size.height > 0 && <ForceGraph {...props} width={props.width ?? size.width} height={props.height ?? size.height} />}
  </div>
}
