import { useMemo } from 'react'
import ForceGraph2D from 'react-force-graph-2d'
import { useLinks } from '../../hooks/useLinks'
import { useNotes } from '../../hooks/useNotes'
import { useHnotes } from '@hnote-engine'
import type { EntityType } from '../../lib/api/types'

type GraphNode = { id: string; type: EntityType; label: string }
type GraphLink = { source: string; target: string }

function nodeKey(type: EntityType, id: string): string {
  return `${type}:${id}`
}

export function GraphScreen() {
  const { data: links = [] } = useLinks()
  const { data: notes = [] } = useNotes()
  const { data: hnotes = [] } = useHnotes()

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

    return { nodes: Array.from(nodes.values()), links: graphLinks }
  }, [links, notes, hnotes])

  if (graphData.nodes.length === 0) {
    return (
      <div className="flex h-full flex-1 items-center justify-center">
        <p className="text-sm text-neutral-600">No links yet. Use "Link..." on a note to get started.</p>
      </div>
    )
  }

  return (
    <div className="flex-1 h-full">
      <ForceGraph2D
        graphData={graphData}
        nodeLabel="label"
        nodeAutoColorBy="type"
        backgroundColor="#0a0a0a"
        linkColor={() => 'rgba(160,160,170,0.55)'}
        linkWidth={1.5}
      />
    </div>
  )
}
