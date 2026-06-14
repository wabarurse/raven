export type ApiError = {
  code: string
  message: string
}

export type Category = {
  id: string
  name: string
  icon: string | null
  color: string | null
  createdAt: string
}

export type Subcategory = {
  id: string
  categoryId: string
  name: string
  createdAt: string
}

export type Note = {
  id: string
  categoryId: string | null
  subcategoryId: string | null
  content: string
  isPinned: boolean
  createdAt: string
  updatedAt: string
}

export type Hnote = {
  id: string
  categoryId: string | null
  subcategoryId: string | null
  title: string | null
  previewUrl: string | null
  isPinned: boolean
  createdAt: string
  updatedAt: string
}
