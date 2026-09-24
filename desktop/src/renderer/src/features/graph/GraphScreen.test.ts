import React, { act, createElement } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { EntityLink } from '@graph'
import { GraphScreen } from './GraphScreen'

type GraphData = {
  nodes: { id: string; label: string; degree: number }[]
  links: { source: string; target: string }[]
}

const fixture = vi.hoisted(() => ({
  links: undefined as EntityLink[] | undefined,
  graph: undefined as GraphData | undefined,
  notes: [{ id: 'same', title: 'Connected note', content: 'Independent body' }, { id: 'isolated', title: 'Isolated note', content: 'Unlinked body' }],
  hnotes: [{ id: 'same', title: 'Handwriting' }],
  files: [{ id: 'same', name: 'Attachment.pdf' }],
}))

vi.mock('../../hooks/useLinks', () => ({ useLinks: () => ({ data: fixture.links }) }))
vi.mock('../notes/NotesList', () => ({ NotesList: () => null }))
vi.mock('../../hooks/useNotes', () => ({ useNotes: () => ({ data: fixture.notes }) }))
vi.mock('@hnote-engine', () => ({ useHnotes: () => ({ data: fixture.hnotes }) }))
vi.mock('../../lib/appState', () => ({ useAppState: () => ({ openEntity: vi.fn() }) }))
vi.mock('@notes-engine', async importOriginal => ({ ...await importOriginal<typeof import('@notes-engine')>(), useFiles: () => ({ data: fixture.files }), useCreateNote: () => ({ mutateAsync: vi.fn() }) }))
vi.mock('@graph', async importOriginal => ({
  ...await importOriginal<typeof import('@graph')>(),
  Graph: ({ nodes, links }: GraphData) => { fixture.graph = { nodes, links }; return null },
}))

describe('GraphScreen connected vertices', () => {
  let container: HTMLDivElement
  let root: Root

  async function render(links?: EntityLink[]) {
    fixture.links = links
    fixture.graph = undefined
    await act(async () => root.render(createElement(GraphScreen)))
  }

  beforeEach(() => {
    // Vitest uses the classic JSX transform; the app build uses automatic JSX.
    vi.stubGlobal('React', React)
    ;(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true
    localStorage.clear()
    // These specs are about link visibility across entity types, so turn the
    // Attachments toggle on (it is off by default) to keep file nodes in play.
    localStorage.setItem('twozero.graph.settings', JSON.stringify({ attachments: true, version: 2 }))
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
  })

  afterEach(async () => {
    await act(async () => root.unmount())
    container.remove()
    vi.unstubAllGlobals()
  })

  it('shows both endpoints only, with typed IDs and degree-based labels', async () => {
    await render([
      { entityAType: 'note', entityAId: 'same', entityBType: 'hnote', entityBId: 'same' },
    ])

    expect(fixture.graph).toMatchObject({
      nodes: [
        { id: 'note:same', type: 'note', label: 'Connected note', degree: 1 },
        { id: 'hnote:same', type: 'hnote', label: 'Handwriting', degree: 1 },
      ],
      links: [{ source: 'note:same', target: 'hnote:same' }],
    })
  })

  it('shows no vertices before links load or when every entity is isolated', async () => {
    for (const links of [undefined, []]) {
      await render(links)
      expect(fixture.graph).toBeUndefined()
      expect(container.textContent).toContain('Link items to see them in the graph.')
    }
  })

  it('recalculates visibility when links are added or removed', async () => {
    const first = { entityAType: 'note', entityAId: 'same', entityBType: 'hnote', entityBId: 'same' }
    const second = { entityAType: 'file', entityAId: 'same', entityBType: 'hnote', entityBId: 'same' }
    await render([first, second])
    expect(fixture.graph?.nodes.map((node) => node.id)).toEqual([
      'file:same', 'note:same', 'hnote:same',
    ])
    await render([second])
    expect(fixture.graph?.nodes.map((node) => node.id)).toEqual(['file:same', 'hnote:same'])
    await render([])
    expect(fixture.graph).toBeUndefined()
  })

  it('retains dangling endpoints and self-links with nonzero degree', async () => {
    await render([
      { entityAType: 'note', entityAId: 'same', entityBType: 'file', entityBId: 'missing-file' },
      { entityAType: 'hnote', entityAId: 'same', entityBType: 'hnote', entityBId: 'same' },
    ])
    expect(fixture.graph?.nodes.map(({ id, degree }) => ({ id, degree }))).toEqual([
      { id: 'note:same', degree: 1 },
      { id: 'hnote:same', degree: 2 },
      { id: 'file:missing-file', degree: 1 },
    ])
    expect(fixture.graph?.links).toHaveLength(2)
  })
})
