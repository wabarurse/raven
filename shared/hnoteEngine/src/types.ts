import type { ReactNode } from 'react'

export type ApiError = {
  code: string
  message: string
}

export type Hnote = {
  id: string
  title: string | null
  previewUrl: string | null
  isPinned: boolean
  createdAt: string
  updatedAt: string
}

export type HnotePageImage = {
  id: string
  x: number
  y: number
  width: number
  height: number
  rotation: number
  url: string
  createdAt: string
  updatedAt: string
}

export type HnotePage = {
  id: string
  hnoteId: string
  position: number
  drawingUrl: string | null
  previewUrl: string | null
  backgroundUrl: string | null
  /** Page template rendered procedurally behind the canvas: 'blank' | 'dark' |
   * 'grid' | 'lined'. Ignored when backgroundUrl (PDF import) is set. */
  template: string
  images: HnotePageImage[]
  createdAt: string
  updatedAt: string
}

export type HnoteEngineProps = {
  hnoteId: string
  isMobile: boolean
  onDeleted?: () => void
  renderLinkPicker?: (props: { entityId: string; onClose: () => void }) => ReactNode
}
