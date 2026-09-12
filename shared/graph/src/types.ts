// Public data model + prop contract for the unified <Graph> component.
// Kept framework-agnostic: the same types drive the Electron/web wrapper, the
// React Native WebView wrapper, and the bundled web core.

// Node type is an OPEN union: `note` and `hnote` are supported today, but the
// `(string & {})` tail keeps autocomplete while allowing future entity types
// (`event`, `task`, `habit`, …) to be added by extending NODE_SYMBOLS only.
export type NodeType = 'note' | 'hnote' | (string & {})

export interface GraphNode {
  id: string
  label: string
  type: NodeType
  /** Node size (react-force-graph `val`). */
  val: number
  degree?: number
  missing?: boolean
  tags?: string[]
  color?: string
  // Physics fields written by the force simulation / drag pinning. Optional so
  // callers never provide them; present at render time.
  x?: number
  y?: number
  fx?: number
  fy?: number
}

export interface GraphLink {
  source: string
  target: string
  directed?: boolean
}

export interface GraphProps {
  nodes: GraphNode[]
  links: GraphLink[]
  /** When set, node labels are matched (case-insensitive substring); non-matches dim. Overrides hover. */
  searchQuery?: string
  onNodeClick?: (id: string) => void
  /** Explicit canvas size; defaults to the container/viewport when omitted. */
  width?: number
  height?: number
  display?: { scope?: 'all' | 'notes'; arrows: boolean; labels: number; nodeSize: number; linkWidth: number; repel: number }
  resetToken?: number
}

// ---- WebView bridge protocol (RN <-> bundled web core) ----

/** Props pushed from the native wrapper INTO the WebView. */
export interface GraphInboundMessage {
  type: 'props'
  nodes: GraphNode[]
  links: GraphLink[]
  searchQuery?: string
  width?: number
  height?: number
  display?: GraphProps['display']
  resetToken?: number
}

/** Events emitted FROM the WebView back to the native wrapper. */
export type GraphOutboundMessage =
  | { type: 'ready' }
  | { type: 'nodeClick'; id: string }
  | { type: 'error'; message: string }
