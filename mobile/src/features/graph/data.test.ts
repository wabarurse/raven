import { describe, expect, it } from 'vitest'
import { buildEntityGraph, parseSavedGraphs, routeForGraphNode } from './data'

describe('buildEntityGraph', () => {
  it('keeps unlinked entities and sizes linked nodes by degree', () => {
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

    expect(graph.nodes.map((node) => node.id)).toEqual(['note:n1', 'todo:t1', 'habit:h1'])
    expect(graph.nodes.find((node) => node.id === 'note:n1')?.val).toBe(2)
    expect(graph.nodes.find((node) => node.id === 'habit:h1')?.val).toBe(1)
    expect(graph.links).toEqual([{ source: 'note:n1', target: 'todo:t1' }])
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

  it('ignores malformed and unsupported nodes', () => {
    expect(routeForGraphNode('missing-separator')).toBeNull()
    expect(routeForGraphNode('file:f1')).toBeNull()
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
