// Shared types come from the notes engine; platform-specific types are defined here.
export type { Note, FileAsset, ApiError, EntityType, Link } from '@notes-engine'

export type Hnote = {
  id: string
  title: string | null
  previewUrl: string | null
  isPinned: boolean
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

export type Connection = {
  id: string
  application: string
  scopes: string[]
  displayName: string | null
  tokenExpiresAt: string | null
  /** WAB-217: Linear workspace URL key; null for other applications. */
  workspace: string | null
  createdAt: string
  updatedAt: string
}
