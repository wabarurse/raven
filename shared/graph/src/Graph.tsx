// Electron / web wrapper: the DOM can host react-force-graph-2d directly, so we
// just render the shared core. Metro swaps this for Graph.native.tsx on mobile.
import { ForceGraph } from './core/ForceGraph'
import type { GraphProps } from './types'

export function Graph(props: GraphProps) {
  return <ForceGraph {...props} />
}
