// Unified public API. Metro resolves `./Graph` to Graph.native.tsx on mobile
// (WebView) and Vite/desktop-tsc resolve it to Graph.tsx (direct render).
export { Graph } from './Graph'
export type {
  GraphNode,
  GraphLink,
  GraphProps,
  NodeType,
  GraphInboundMessage,
  GraphOutboundMessage,
} from './types'
export { NODE_SYMBOLS, DEFAULT_SYMBOL, symbolFor } from './core/symbols'
export type { NodeShape, NodeSymbol } from './core/symbols'
export { compareByDegree, degreeFor, entityDegrees, entityKey, graphLabelFontSize } from './degree'
export type { EntityLink, EntityRef } from './degree'
export { buildGraph, DEFAULT_GRAPH_SETTINGS, normalizeGraphSettings, parseGraphViews } from './model'
export type { GraphSettings, SavedGraph } from './model'
