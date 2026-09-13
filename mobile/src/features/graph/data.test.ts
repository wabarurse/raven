import { describe, expect, it } from 'vitest'
import { buildEntityGraph, parseSavedGraphs, routeForGraphNode } from './data'

describe('buildEntityGraph', () => {
  it('excludes unlinked entities and sizes both linked endpoints by degree', () => {
    const graph = buildEntityGraph(
      [
        { type: 'note', id: 'n1', label: 'Alpha' },
        { type: 'todo', id: 't1', label: 'Ship it' },
        { type: 'habit', id: 'h1', label: 'Walk' },
      ],
      [
        {
          entityAType: 'note',
          entityAId: 'n1',
          entityBType: 'todo',
          entityBId: 't1',
        },
      ],
    )

    expect(graph.nodes.map((node) => node.id)).toEqual(['note:n1', 'todo:t1'])
    expect(graph.nodes.find((node) => node.id === 'note:n1')?.val).toBe(2)
    expect(graph.nodes.find((node) => node.id === 'todo:t1')?.val).toBe(2)
    expect(graph.links).toEqual([{ source: 'note:n1', target: 'todo:t1' }])
  })

  it('returns an empty graph when there are no links, including after the last link is removed', () => {
    const entities = [{ type: 'note' as const, id: 'n1', label: 'Alpha' }]
    const link = { entityAType: 'note', entityAId: 'n1', entityBType: 'file', entityBId: 'f1' }
    expect(buildEntityGraph([], [])).toEqual({ nodes: [], links: [] })
    expect(buildEntityGraph(entities, [link]).nodes).toHaveLength(2)
    expect(buildEntityGraph(entities, [])).toEqual({ nodes: [], links: [] })
  })

  it('keeps typed endpoints distinct and includes self-links', () => {
    const entities = (['note', 'hnote', 'todo', 'event', 'habit'] as const).map((type) => ({
      type, id: 'same', label: type,
    }))
    const links = [
      { entityAType: 'hnote', entityAId: 'same', entityBType: 'event', entityBId: 'same' },
      { entityAType: 'habit', entityAId: 'same', entityBType: 'habit', entityBId: 'same' },
    ]
    expect(buildEntityGraph(entities, links).nodes.map(({ id, val }) => ({ id, val }))).toEqual([
      { id: 'hnote:same', val: 2 },
      { id: 'event:same', val: 2 },
      { id: 'habit:same', val: 3 },
    ])
    expect(buildEntityGraph(entities, links.slice(1)).nodes.map((node) => node.id)).toEqual(['habit:same'])
  })

  it('renders dangling link endpoints as placeholders', () => {
    const graph = buildEntityGraph([], [
      {
        entityAType: 'event',
        entityAId: 'event-123456789',
        entityBType: 'file',
        entityBId: 'file-123456789',
      },
    ])

    expect(graph.nodes).toEqual([
      {
        id: 'event:event-123456789',
        type: 'event',
        label: 'event (event-12)',
        val: 2,
      },
      {
        id: 'file:file-123456789',
        type: 'file',
        label: 'file (file-123)',
        val: 2,
      },
    ])
  })
})

describe('routeForGraphNode', () => {
  it('routes supported entities and preserves the full id', () => {
    expect(routeForGraphNode('note:abc:def')).toBe('/notes/abc:def')
    expect(routeForGraphNode('habit:h1')).toBe('/habits/h1')
  })

  it('opens attachments from file graph nodes', () => { expect(routeForGraphNode('file:f1')).toBe('/files/f1') })

  it('ignores malformed and unsupported nodes', () => {
    expect(routeForGraphNode('missing-separator')).toBeNull()
    expect(routeForGraphNode('email:e1')).toBeNull()
  })
})

describe('parseSavedGraphs', () => {
  it('keeps valid named graphs and ignores corrupt entries', () => {
    expect(
      parseSavedGraphs(
        JSON.stringify([
          { id: 'g1', name: 'Work' },
          { id: 42, name: 'Invalid' },
          { id: 'g2', name: 'Personal' },
        ]),
      ),
    ).toEqual([
      { id: 'g1', name: 'Work' },
      { id: 'g2', name: 'Personal' },
    ])
    expect(parseSavedGraphs('{')).toEqual([])
  })
})
