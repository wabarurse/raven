export type ApiError = {
  code: string
  message: string
}

export type Note = {
  id: string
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

export type HnotePage = {
  id: string
  hnoteId: string
  position: number
  drawingUrl: string | null
  previewUrl: string | null
  createdAt: string
  updatedAt: string
}
