import { entityDegrees, entityKey, type EntityLink } from '@graph/degree'
import type { GraphLink, GraphNode } from '@graph/types'
import type { EntityType } from '../../lib/api/types'

export type GraphEntity = {
  type: EntityType
  id: string
  label: string
}

export type EntityGraphData = {
  nodes: GraphNode[]
  links: GraphLink[]
}

export type SavedGraph = {
  id: string
  name: string
}

export const SAVED_GRAPHS_KEY = 'twozero.saved-graphs'

const ROUTE_SEGMENT: Partial<Record<EntityType, string>> = {
  note: 'notes',
  file: 'files',
  hnote: 'hnotes',
  todo: 'todos',
  event: 'events',
  habit: 'habits',
}

function placeholderLabel(type: string, id: string): string {
  return `${type} (${id.slice(0, 8)})`
}

/**
 * Build the shared graph component's platform-neutral data contract using only
 * entities with at least one incident link. A stale link still gets visible
 * placeholder endpoints so one deleted row cannot make the whole edge vanish.
 */
export function buildEntityGraph(
  entities: readonly GraphEntity[],
  entityLinks: readonly EntityLink[],
): EntityGraphData {
  const nodes = new Map<string, GraphNode>()

  for (const entity of entities) {
    const id = entityKey(entity.type, entity.id)
    nodes.set(id, {
      id,
      type: entity.type,
      label: entity.label,
      val: 1,
    })
  }

  const links = entityLinks.map((link) => {
    const source = entityKey(link.entityAType, link.entityAId)
    const target = entityKey(link.entityBType, link.entityBId)

    if (!nodes.has(source)) {
      nodes.set(source, {
        id: source,
        type: link.entityAType,
        label: placeholderLabel(link.entityAType, link.entityAId),
        val: 1,
      })
    }
    if (!nodes.has(target)) {
      nodes.set(target, {
        id: target,
        type: link.entityBType,
        label: placeholderLabel(link.entityBType, link.entityBId),
        val: 1,
      })
    }

    return { source, target }
  })

  const degrees = entityDegrees(entityLinks)
  for (const node of nodes.values()) {
    // Let connections carry visual weight.
    node.val = 1 + (degrees.get(node.id) ?? 0)
  }

  return {
    nodes: Array.from(nodes.values()).filter((node) => (degrees.get(node.id) ?? 0) > 0),
    links,
  }
}

/** Resolve a typed graph node key to a mobile detail route, if one exists. */
export function routeForGraphNode(nodeId: string): string | null {
  const separator = nodeId.indexOf(':')
  if (separator <= 0 || separator === nodeId.length - 1) return null

  const type = nodeId.slice(0, separator) as EntityType
  const id = nodeId.slice(separator + 1)
  const segment = ROUTE_SEGMENT[type]
  return segment ? `/${segment}/${id}` : null
}

export function parseSavedGraphs(value: string | null): SavedGraph[] {
  if (!value) return []
  try {
    const parsed: unknown = JSON.parse(value)
    if (!Array.isArray(parsed)) return []
    return parsed.filter(
      (graph): graph is SavedGraph =>
        typeof graph === 'object' &&
        graph !== null &&
        typeof graph.id === 'string' &&
        typeof graph.name === 'string',
    )
  } catch {
    return []
  }
}
