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

export type FileAsset = {
  id: string
  name: string
  mimeType: string
  sizeBytes: number
  url: string
  thumbnailUrl: string | null
  isPinned: boolean
  createdAt: string
  updatedAt: string
}

export type EntityType = 'note' | 'hnote' | 'todo' | 'event' | 'habit' | 'file' | 'email'

export type Link = {
  id: string
  entityAType: EntityType
  entityAId: string
  entityBType: EntityType
  entityBId: string
  createdAt: string
}
