import type { GraphLink, GraphNode } from './types'
import type { EntityLink } from './degree'

export type GraphSettings = {
  scope: 'all' | 'notes'; query: string; orphans: boolean; existingOnly: boolean
  focus: string; depth: number; incoming: boolean; outgoing: boolean; neighbors: boolean
  tags: boolean; attachments: boolean; arrows: boolean; labels: number; nodeSize: number; linkWidth: number; repel: number
  groups: { query: string; color: string }[]
  /** Bumped when a default flips, so a stored blob written under the old default is not mistaken for a choice. */
  version: 2
}
// Attachments are off by default so the app's graph matches the shared web
// graph (backend/internal/share/graph.go), which never draws them; the
// Attachments toggle in the graph settings turns them back on.
export const DEFAULT_GRAPH_SETTINGS: GraphSettings = {
  scope: 'all', query: '', orphans: false, existingOnly: false, focus: '', depth: 1,
  incoming: true, outgoing: true, neighbors: false, tags: false, attachments: false,
  arrows: false, labels: 1, nodeSize: 1, linkWidth: 1.5, repel: 240, groups: [], version: 2,
}
export type SavedGraph = { id: string; name: string; settings: GraphSettings }

export function normalizeGraphSettings(value: unknown): GraphSettings {
  const result = { ...DEFAULT_GRAPH_SETTINGS, groups: [] as GraphSettings['groups'] }
  if (!value || typeof value !== 'object') return result
  const source = value as Record<string, unknown>
  if (source.scope === 'notes') result.scope = 'notes'
  for (const key of ['query', 'focus'] as const) if (typeof source[key] === 'string') result[key] = source[key]
  for (const key of ['orphans', 'existingOnly', 'incoming', 'outgoing', 'neighbors', 'tags', 'arrows'] as const) if (typeof source[key] === 'boolean') result[key] = source[key]
  // Before version 2 attachments defaulted to on and every stored blob carried that default; only a version-2 blob records a choice.
  if (source.version === 2 && typeof source.attachments === 'boolean') result.attachments = source.attachments
  for (const [key, low, high] of [['depth', 1, 5], ['labels', 0, 2], ['nodeSize', 0.5, 3], ['linkWidth', 0.5, 5], ['repel', 20, 800]] as const) {
    if (typeof source[key] === 'number' && Number.isFinite(source[key])) result[key] = Math.max(low, Math.min(high, source[key]))
  }
  result.depth = Math.round(result.depth)
  if (Array.isArray(source.groups)) result.groups = source.groups.filter(group => group && typeof group.query === 'string' && /^#[0-9a-f]{6}$/i.test(group.color)).map(group => ({ query: group.query, color: group.color }))
  return result
}

export function parseGraphViews(value: string | null): SavedGraph[] {
  try {
    const parsed = JSON.parse(value ?? '[]')
    return Array.isArray(parsed) ? parsed.filter(g => g && typeof g.id === 'string' && typeof g.name === 'string').map(g => ({ id: g.id, name: g.name, settings: normalizeGraphSettings(g.settings) })) : []
  } catch { return [] }
}

export type GraphEntity = { type: string; id: string; label: string; tags?: string[] }
export type NoteGraphReference = { sourceId: string; targetId?: string; target: string; ambiguous?: boolean }

/** Pure, non-mutating graph construction. Authored relationships and references are distinct inputs. */
export function buildGraph(entities: readonly GraphEntity[], relationships: readonly EntityLink[], references: readonly NoteGraphReference[], settings: GraphSettings) {
  const nodes = new Map<string, GraphNode>()
  const links: GraphLink[] = []
  for (const entity of entities) nodes.set(`${entity.type}:${entity.id}`, { id: `${entity.type}:${entity.id}`, label: entity.label, type: entity.type, val: 1, tags: entity.tags })
  const add = (source: string, target: string, directed: boolean) => {
    if ((source === target && directed) || links.some(l => l.source === source && l.target === target && l.directed === directed)) return
    links.push({ source, target, directed })
    for (const id of [source, target]) if (!nodes.has(id)) nodes.set(id, { id, type: id.split(':')[0], label: id.slice(id.indexOf(':') + 1), val: 1, missing: true })
  }
  if (settings.scope === 'all') for (const edge of relationships) add(`${edge.entityAType}:${edge.entityAId}`, `${edge.entityBType}:${edge.entityBId}`, false)
  for (const ref of references) {
    if (/^(hnote|file|email):/.test(ref.target)) {
      if (settings.scope === 'all' || (ref.target.startsWith('file:') && settings.attachments)) add(`note:${ref.sourceId}`, ref.target.split('#')[0], true)
    } else add(`note:${ref.sourceId}`, ref.targetId ? `note:${ref.targetId}` : `missing:${ref.target.split('#')[0]}`, true)
  }
  if (settings.tags) for (const entity of entities.filter(e => e.type === 'note')) for (const tag of entity.tags ?? []) {
    const id = `tag:${tag}`
    nodes.set(id, { id, type: 'tag', label: `#${tag}`, val: 1 })
    add(`note:${entity.id}`, id, true)
  }
  let allowed = new Set([...nodes.values()].filter(n => {
    if (settings.existingOnly && n.missing) return false
    if (n.type === 'file' && !settings.attachments) return false
    if (settings.scope === 'notes' && !['note', 'missing', 'tag', 'file'].includes(n.type)) return false
    const query = settings.query.trim().toLocaleLowerCase()
    return !query || (query.startsWith('tag:') ? n.tags?.some(t => t.toLocaleLowerCase() === query.slice(4).replace(/^#/, '')) : n.label.toLocaleLowerCase().includes(query))
  }).map(n => n.id))
  const traversed = new Set<GraphLink>()
  const connected = new Set(links.flatMap(link => [link.source, link.target]))
  if (settings.focus) {
    const included = new Set([settings.focus])
    let frontier = [settings.focus]
    for (let depth = 0; depth < settings.depth; depth++) {
      const next = new Set<string>()
      for (const id of frontier) for (const link of links) {
        if (link.source === id && (settings.outgoing || !link.directed)) { next.add(link.target); traversed.add(link) }
        if (link.target === id && (settings.incoming || !link.directed)) { next.add(link.source); traversed.add(link) }
      }
      frontier = [...next].filter(id => !included.has(id))
      frontier.forEach(id => included.add(id))
    }
    allowed = new Set([...allowed].filter(id => included.has(id)))
  }
  const visibleLinks = links.filter(link => {
    if (!allowed.has(link.source) || !allowed.has(link.target)) return false
    if (!settings.focus) return true
    if (link.source === settings.focus) return settings.outgoing || !link.directed
    if (link.target === settings.focus) return settings.incoming || !link.directed
    return settings.neighbors || traversed.has(link)
  })
  const degree = new Map<string, number>()
  for (const l of visibleLinks) for (const id of [l.source, l.target]) degree.set(id, (degree.get(id) ?? 0) + 1)
  const visibleNodes = [...nodes.values()].filter(n => allowed.has(n.id) && (settings.orphans || connected.has(n.id) || n.id === settings.focus)).map(n => {
    const group = settings.groups.find(g => g.query && (g.query.startsWith('tag:') ? n.tags?.includes(g.query.slice(4).replace(/^#/, '')) : n.label.toLocaleLowerCase().includes(g.query.toLocaleLowerCase())))
    return { ...n, val: 1 + (degree.get(n.id) ?? 0), degree: degree.get(n.id) ?? 0, color: group?.color }
  })
  return { nodes: visibleNodes, links: visibleLinks }
}
