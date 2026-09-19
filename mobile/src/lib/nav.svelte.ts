// Mobile navigation: three tabs (the Expo app's Notes / Handwritten / Graph
// tab bar) and a stack of full-screen routes pushed over them (a note, an
// attachment, a handwritten note). The shared UI navigates through
// `app.openEntity` / `app.setActiveView` (spotlight, graph, links); main.ts
// installs `navigator` below as their handler.
import type { EntityType } from '@notes-engine/types'
import type { Navigator, View } from '@ui/lib/appState.svelte'

export type Tab = 'notes' | 'hnotes' | 'graph'
export type Route =
  | { kind: 'note'; id: string; offset?: number }
  | { kind: 'file'; id: string }
  | { kind: 'hnote'; id: string }

class Nav {
  tab = $state<Tab>('notes')
  stack = $state<Route[]>([])
  /** Bumped on every navigation so a screen can key on "this visit". */
  visit = $state(0)

  get top(): Route | undefined {
    return this.stack.at(-1)
  }

  push = (route: Route): void => { this.stack = [...this.stack, route]; this.visit++ }
  /** Swap the top route (note → note keeps the stack one deep, like router.replace). */
  replace = (route: Route): void => { this.stack = [...this.stack.slice(0, -1), route]; this.visit++ }
  back = (): void => { if (this.stack.length) { this.stack = this.stack.slice(0, -1); this.visit++ } }
  /** Show a tab with nothing pushed over it. */
  goTab = (tab: Tab): void => { this.tab = tab; this.stack = []; this.visit++ }

  openNote = (id: string, offset?: number): void => {
    if (this.top?.kind === 'note') this.replace({ kind: 'note', id, offset })
    else this.push({ kind: 'note', id, offset })
  }
}

export const nav = new Nav()

const TAB_FOR_VIEW: Partial<Record<View, Tab>> = { notes: 'notes', files: 'notes', hnotes: 'hnotes', graph: 'graph' }

export const navigator: Navigator = {
  showView: (view) => { const tab = TAB_FOR_VIEW[view]; if (tab) nav.goTab(tab) },
  openEntity: (type: EntityType, id: string) => {
    if (type === 'note') nav.openNote(id)
    else if (type === 'file') nav.push({ kind: 'file', id })
    else if (type === 'hnote') nav.push({ kind: 'hnote', id })
  },
}
