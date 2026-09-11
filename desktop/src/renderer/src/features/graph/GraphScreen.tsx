import { useEffect, useMemo, useState } from 'react'
import ForceGraph2D from 'react-force-graph-2d'
import { entityDegrees, graphLabelFontSize } from '@graph'
import { useLinks } from '../../hooks/useLinks'
import { useNotes } from '../../hooks/useNotes'
import { useHnotes } from '@hnote-engine'
import { useTodos } from '../../hooks/useTodos'
import { useEvents } from '../../hooks/useEvents'
import { useHabits } from '../../hooks/useHabits'
import type { EntityType } from '../../lib/api/types'

type GraphNode = {
  id: string
  type: EntityType
  label: string
  degree?: number
  x?: number
  y?: number
}
type GraphLink = { source: string; target: string }
type SavedGraph = { id: string; name: string }

const SAVED_GRAPHS_KEY = 'twozero.saved-graphs'

function loadSavedGraphs(): SavedGraph[] {
  try {
    const value: unknown = JSON.parse(localStorage.getItem(SAVED_GRAPHS_KEY) ?? '[]')
    if (!Array.isArray(value)) return []
    return value.filter(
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

const NODE_COLORS: Record<EntityType, string> = {
  note: '#60a5fa',
  hnote: '#fb923c',
  todo: '#4ade80',
  event: '#a78bfa',
  habit: '#f472b6',
  file: '#94a3b8',
  email: '#22d3ee',
}

const GRAPH_LEGEND: { type: EntityType; label: string }[] = [
  { type: 'note', label: 'Notes' },
  { type: 'hnote', label: 'Handwritten' },
  { type: 'todo', label: 'Todos' },
  { type: 'event', label: 'Events' },
  { type: 'habit', label: 'Habits' },
]

function nodeKey(type: EntityType, id: string): string {
  return `${type}:${id}`
}

export function GraphScreen() {
  const [savedGraphs, setSavedGraphs] = useState(loadSavedGraphs)
  const [editingGraphId, setEditingGraphId] = useState<string | null>(null)
  const { data: links = [] } = useLinks()
  const { data: notes = [] } = useNotes()
  const { data: hnotes = [] } = useHnotes()
  const { data: todos = [] } = useTodos()
  const { data: events = [] } = useEvents()
  const { data: habits = [] } = useHabits()

  useEffect(() => {
    localStorage.setItem(SAVED_GRAPHS_KEY, JSON.stringify(savedGraphs))
  }, [savedGraphs])

  function createGraph() {
    const id = crypto.randomUUID()
    setSavedGraphs((graphs) => [...graphs, { id, name: 'Untitled graph' }])
    setEditingGraphId(id)
  }

  function renameGraph(id: string, name: string) {
    setSavedGraphs((graphs) => graphs.map((graph) => (graph.id === id ? { ...graph, name } : graph)))
  }

  const graphData = useMemo(() => {
    const nodes = new Map<string, GraphNode>()

    for (const note of notes) {
      nodes.set(nodeKey('note', note.id), {
        id: nodeKey('note', note.id),
        type: 'note',
        label: note.content.slice(0, 40) || 'Empty note',
      })
    }
    for (const hnote of hnotes) {
      nodes.set(nodeKey('hnote', hnote.id), {
        id: nodeKey('hnote', hnote.id),
        type: 'hnote',
        label: hnote.title ?? 'Untitled',
      })
    }
    for (const todo of todos) {
      nodes.set(nodeKey('todo', todo.id), {
        id: nodeKey('todo', todo.id),
        type: 'todo',
        label: todo.name || 'Untitled todo',
      })
    }
    for (const event of events) {
      nodes.set(nodeKey('event', event.id), {
        id: nodeKey('event', event.id),
        type: 'event',
        label: event.name || 'Untitled event',
      })
    }
    for (const habit of habits) {
      nodes.set(nodeKey('habit', habit.id), {
        id: nodeKey('habit', habit.id),
        type: 'habit',
        label: habit.name || 'Untitled habit',
      })
    }

    const graphLinks: GraphLink[] = links.map((link) => {
      const aKey = nodeKey(link.entityAType, link.entityAId)
      const bKey = nodeKey(link.entityBType, link.entityBId)

      // Dangling links (entity deleted, no cascade) still render as a
      // placeholder node rather than being silently dropped.
      if (!nodes.has(aKey)) {
        nodes.set(aKey, { id: aKey, type: link.entityAType, label: `${link.entityAType} (${link.entityAId.slice(0, 8)})` })
      }
      if (!nodes.has(bKey)) {
        nodes.set(bKey, { id: bKey, type: link.entityBType, label: `${link.entityBType} (${link.entityBId.slice(0, 8)})` })
      }

      return { source: aKey, target: bKey }
    })

    const degrees = entityDegrees(links)
    return {
      nodes: Array.from(nodes.values(), (node) => ({
        ...node,
        degree: degrees.get(node.id) ?? 0,
      })).filter((node) => node.degree > 0),
      links: graphLinks,
    }
  }, [events, habits, hnotes, links, notes, todos])

  return (
    <div className="relative h-full flex-1">
      <div className="absolute left-3 top-3 z-10 flex flex-wrap gap-x-3 gap-y-1 rounded-md bg-neutral-950/80 px-3 py-2 text-xs text-neutral-400 backdrop-blur">
        {GRAPH_LEGEND.map(({ type, label }) => (
          <span key={type} className="flex items-center gap-1.5">
            <span
              className="h-2 w-2 rounded-full"
              style={{ backgroundColor: NODE_COLORS[type] }}
            />
            {label}
          </span>
        ))}
      </div>
      <div className="absolute right-3 top-3 z-10 w-56 rounded-md border border-neutral-800 bg-neutral-950/90 p-2 backdrop-blur">
        <button
          type="button"
          onClick={createGraph}
          className="mb-2 w-full rounded bg-neutral-800 px-2 py-1.5 text-left text-sm text-neutral-200 hover:bg-neutral-700"
        >
          + New graph
        </button>
        <div className="space-y-1">
          {savedGraphs.map((graph, index) => (
            <input
              key={graph.id}
              autoFocus={graph.id === editingGraphId}
              aria-label={`Graph name ${index + 1}`}
              value={graph.name}
              onChange={(event) => renameGraph(graph.id, event.target.value)}
              onBlur={() => setEditingGraphId(null)}
              onKeyDown={(event) => {
                if (event.key === 'Enter') event.currentTarget.blur()
              }}
              className="w-full rounded bg-neutral-900 px-2 py-1 text-sm text-neutral-300 outline-none focus:ring-1 focus:ring-neutral-600"
            />
          ))}
        </div>
      </div>
      {graphData.nodes.length === 0 ? (
        <div className="flex h-full items-center justify-center">
          <p className="text-sm text-neutral-600">No linked items yet. Link items to see them in the graph.</p>
        </div>
      ) : (
        <ForceGraph2D
          graphData={graphData}
          nodeLabel="label"
          nodeColor={(node) => NODE_COLORS[(node as GraphNode).type]}
          nodeCanvasObjectMode={() => 'after'}
          nodeCanvasObject={(node, ctx, globalScale) => {
            const graphNode = node as GraphNode
            const fontSize = graphLabelFontSize(graphNode.degree ?? 0) / globalScale
            ctx.font = `600 ${fontSize}px sans-serif`
            ctx.fillStyle = '#e5e5e5'
            ctx.textAlign = 'center'
            ctx.textBaseline = 'top'
            ctx.fillText(graphNode.label, graphNode.x ?? 0, (graphNode.y ?? 0) + 6)
          }}
          backgroundColor="#0a0a0a"
          linkColor={() => 'rgba(160,160,170,0.55)'}
          linkWidth={1.5}
        />
      )}
    </div>
  )
}
