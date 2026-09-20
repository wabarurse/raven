export type ApiError = {
  code: string
  message: string
}

export type Note = {
  id: string
  title: string
  content: string
  /**
   * WAB-233: the user-facing concept is a BOOKMARK. The SQLite column and the
   * server wire field are still named `is_pinned`/`isPinned` (renaming them
   * would need a database migration and would break sync against a deployed
   * backend), so the translation happens in local/repo.ts.
   */
  isBookmarked: boolean
  /**
   * WAB-45: false until the user publishes the note. Only a public note has a
   * read-only web page at /share/note/{id}; the server 404s every other id.
   */
  isPublic: boolean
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
  /** See Note.isBookmarked — stored as `is_pinned`. */
  isBookmarked: boolean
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
