// Test-only entry for graph-disconnected-groups.spec.ts: v1's React ForceGraph
// core on a page of its own, at a fixed size, with props set by the spec.
import { createRoot } from 'react-dom/client'
import { ForceGraph } from '../../../shared/graph/src/core/ForceGraph'
import type { GraphProps } from '../../../shared/graph/src/types'

declare global {
  interface Window { renderGraph: (props: GraphProps) => void }
}

const root = createRoot(document.getElementById('root')!)
window.renderGraph = (props) => root.render(<ForceGraph {...props} />)
