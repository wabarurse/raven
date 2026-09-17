import React, { act, createElement } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

const fixture = vi.hoisted(() => ({
  files: [
    { id: 'pdf-1', name: 'Quarterly report.pdf', mimeType: 'application/pdf', sizeBytes: 2048 },
    { id: 'img-1', name: 'Aurora.png', mimeType: 'image/png', sizeBytes: 1024 },
  ],
  shared: [] as string[],
}))

vi.mock('@notes-engine', () => ({
  useFiles: () => ({ data: fixture.files }),
  useRenameFile: () => ({ mutateAsync: vi.fn(), isPending: false }),
  attachmentTarget: (file: { id: string; name: string }) => ({ src: 'file:' + file.id, label: file.name, kind: 'pdf' }),
}))
vi.mock('../../lib/appState', () => ({ useAppState: () => ({ openEntity: vi.fn() }) }))
vi.mock('./runtime', () => ({ shareAttachment: (target: { label: string }) => { fixture.shared.push(target.label); return Promise.resolve() } }))

import { AttachmentCatalog, attachmentKind } from './AttachmentCatalog'

describe('attachment catalog list (WAB-236)', () => {
  let container: HTMLDivElement
  let root: Root
  const render = async (props: Record<string, unknown> = {}) => act(async () => root.render(createElement(AttachmentCatalog, props)))
  const section = () => container.querySelector('.attachment-catalog')!
  const toggle = () => container.querySelector<HTMLButtonElement>('.attachment-section-toggle')!
  const rows = () => [...container.querySelectorAll<HTMLElement>('.attachment-file-row')]

  beforeEach(() => {
    // Vitest uses the classic JSX transform; the app build uses automatic JSX.
    vi.stubGlobal('React', React)
    ;(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true
    localStorage.clear()
    fixture.shared = []
    container = document.createElement('div')
    document.body.appendChild(container)
    root = createRoot(container)
  })

  afterEach(async () => {
    await act(async () => root.unmount())
    container.remove()
    vi.unstubAllGlobals()
  })

  it('maps each mime type to its own icon kind', () => {
    expect(attachmentKind('application/pdf')).toBe('pdf')
    expect(attachmentKind('image/png')).toBe('image')
    expect(attachmentKind('image/svg+xml')).toBe('image')
  })

  it('starts collapsed, hiding the rows behind a header that remembers the choice', async () => {
    await render()
    expect(section().getAttribute('data-collapsed')).toBe('true')
    expect(toggle().getAttribute('aria-expanded')).toBe('false')
    expect(toggle().getAttribute('aria-label')).toBe('Attachments')
    expect(rows()).toHaveLength(0)

    await act(async () => toggle().click())
    expect(toggle().getAttribute('aria-expanded')).toBe('true')
    expect(rows()).toHaveLength(2)
    expect(localStorage.getItem('twozero.attachments.collapsed')).toBe('false')

    await act(async () => root.unmount())
    root = createRoot(container)
    await render()
    expect(toggle().getAttribute('aria-expanded')).toBe('true')
  })

  it('gives every row a kind icon and a hover "…" menu naming the file', async () => {
    localStorage.setItem('twozero.attachments.collapsed', 'false')
    await render()
    expect(rows().map(row => [row.querySelector('span')!.textContent, row.dataset.kind])).toEqual([['Aurora.png', 'image'], ['Quarterly report.pdf', 'pdf']])
    for (const row of rows()) {
      const icon = row.querySelector('svg.attachment-icon')!
      expect(icon.classList.contains('attachment-icon-' + row.dataset.kind)).toBe(true)
      expect(icon.getAttribute('aria-hidden')).toBe('true')
    }
    const triggers = [...container.querySelectorAll('.knowledge-file-more')].map(node => node.getAttribute('aria-label'))
    expect(triggers).toEqual(['Actions for Aurora.png', 'Actions for Quarterly report.pdf'])
  })

  it('keeps the insert picker always open and action-free', async () => {
    await render({ onInsert: vi.fn() })
    expect(container.querySelector('.attachment-section-toggle')).toBeNull()
    expect(rows()).toHaveLength(2)
    expect(container.querySelector('.knowledge-file-more')).toBeNull()
    expect(rows()[0].querySelector('button')!.getAttribute('aria-label')).toBe('Insert attachment Aurora.png')
  })
})
