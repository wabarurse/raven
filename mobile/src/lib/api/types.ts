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

export type Todo = {
  id: string
  name: string
  dueDate: string | null
  isCompleted: boolean
  isPinned: boolean
  googleTaskId: string | null
  createdAt: string
  updatedAt: string
}

export type Event = {
  id: string
  name: string
  startDate: string
  endDate: string | null
  isAllDay: boolean
  googleEventId: string | null
  recurrenceRule: string | null
  isPinned: boolean
  createdAt: string
  updatedAt: string
}

export type Habit = {
  id: string
  name: string
  targetDays: number[]
  isPinned: boolean
  currentStreak: number
  createdAt: string
  updatedAt: string
}

export type HabitEntry = {
  habitId: string
  loggedDate: string
  createdAt: string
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
