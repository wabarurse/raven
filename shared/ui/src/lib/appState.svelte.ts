// Which screen is showing and what each screen has selected — lifted to one
// place so the spotlight, deep links and cross-links can drive any screen.

import type { EntityType } from '@notes-engine/types'

export type View = 'notes' | 'files' | 'hnotes' | 'graph' | 'settings'

// Which screen owns each linkable entity type. Email has no screen yet.
const VIEW_FOR_ENTITY: Partial<Record<EntityType, View>> = { note: 'notes', file: 'files', hnote: 'hnotes' }

/**
 * A shell with its own navigation (mobile's screen stack) handles screen and
 * entity opens itself; desktop leaves this unset and switches `activeView`.
 */
export type Navigator = {
  showView: (view: View) => void
  openEntity: (type: EntityType, id: string) => void
}

class AppState {
  activeView = $state<View>('notes')
  /** Selected entity id per feature view. */
  selectedByView = $state<Partial<Record<View, string | undefined>>>({})
  spotlightOpen = $state(false)
  /** Bumped by every `openEntity`, so a screen can react to an open even when the id repeats. */
  openRequest = $state(0)
  navigator: Navigator | undefined = undefined

  setActiveView = (view: View) => {
    if (this.navigator) this.navigator.showView(view)
    else this.activeView = view
  }

  setSelected = (view: View, id: string | undefined) => { this.selectedByView[view] = id }

  /** Switch to the entity's screen and select it (spotlight, links, graph). */
  openEntity = (type: EntityType, id: string) => {
    const view = VIEW_FOR_ENTITY[type]
    if (!view) return
    this.selectedByView[view] = id
    this.spotlightOpen = false
    this.openRequest++
    if (this.navigator) this.navigator.openEntity(type, id)
    else this.activeView = view
  }
}

export const app = new AppState()
