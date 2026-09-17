export type ApiError = {
  code: string
  message: string
}

export type Note = {
  id: string
  title: string
  content: string
  isPinned: boolean
  createdAt: string
  updatedAt: string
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
  images: HnotePageImage[]
  createdAt: string
  updatedAt: string
}

export type EntityType = 'note' | 'hnote' | 'file' | 'email'

export type Link = {
  id: string
  entityAType: EntityType
  entityAId: string
  entityBType: EntityType
  entityBId: string
  createdAt: string
}
