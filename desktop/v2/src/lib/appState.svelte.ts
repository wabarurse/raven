// Which screen is showing and what each screen has selected — lifted to one
// place so the spotlight, deep links and cross-links can drive any screen.

import type { EntityType } from '@notes-engine/types'

export type View = 'notes' | 'files' | 'hnotes' | 'graph' | 'settings'

// Which screen owns each linkable entity type. Email has no screen yet.
const VIEW_FOR_ENTITY: Partial<Record<EntityType, View>> = { note: 'notes', file: 'files', hnote: 'hnotes' }

class AppState {
  activeView = $state<View>('notes')
  /** Selected entity id per feature view. */
  selectedByView = $state<Partial<Record<View, string | undefined>>>({})
  spotlightOpen = $state(false)

  setActiveView = (view: View) => { this.activeView = view }

  setSelected = (view: View, id: string | undefined) => { this.selectedByView[view] = id }

  /** Switch to the entity's screen and select it (spotlight, links, graph). */
  openEntity = (type: EntityType, id: string) => {
    const view = VIEW_FOR_ENTITY[type]
    if (!view) return
    this.selectedByView[view] = id
    this.activeView = view
    this.spotlightOpen = false
  }
}

export const app = new AppState()
