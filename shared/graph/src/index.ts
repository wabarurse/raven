// Public API: the framework-free graph model, degree, cohesion and symbol
// helpers every app shares (the Svelte renderer is the deleted Svelte UI's src/features/graph).
export type {
  GraphNode,
  GraphLink,
  GraphProps,
  NodeType,
} from './types'
export { NODE_SYMBOLS, DEFAULT_SYMBOL, symbolFor } from './core/symbols'
export type { NodeShape, NodeSymbol } from './core/symbols'
export { compareByDegree, degreeFor, entityDegrees, entityKey, graphLabelFontSize } from './degree'
export type { EntityLink, EntityRef } from './degree'
export { COHESION_PER_REPEL, cohesionStrength, createCohesionForce } from './cohesion'
export type { CohesionForce, CohesionNode } from './cohesion'
export { buildGraph, DEFAULT_GRAPH_SETTINGS, normalizeGraphSettings, parseGraphViews } from './model'
export type { GraphSettings, SavedGraph } from './model'
