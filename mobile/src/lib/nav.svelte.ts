// Mobile navigation: two tabs (Notes / Handwritten) and a stack of
// full-screen routes pushed over them (a note, an attachment, a handwritten
// note). The shared UI navigates through `app.openEntity` / `app.setActiveView`
// (links inside notes); main.ts installs `navigator` below as their handler.
//
// The stack also carries what App.svelte needs to animate itself like a native
// navigation controller: which way the last move went (`direction`), how far an
// interactive edge-swipe has dragged the top screen (`drag`), and where each
// list was scrolled when you left it (`scroll`).
import type { EntityType } from '@notes-engine/types'
import type { Navigator, View } from '@ui/lib/appState.svelte'

export type Tab = 'notes' | 'hnotes'
export type Route =
  | { kind: 'note'; id: string; offset?: number; mode?: 'read' | 'live'; focusBody?: boolean }
  | { kind: 'file'; id: string }
  | { kind: 'hnote'; id: string }
/** A route on the stack, with an identity the transition can key on. */
export type Entry = Route & { key: number }

let seq = 0
const entry = (route: Route): Entry => ({ ...route, key: ++seq })

/** How long a screen takes to push, pop or settle (ms) — the one clock every move runs on. */
export const SCREEN_MS = 340


class Nav {
  tab = $state<Tab>('notes')
  stack = $state<Entry[]>([])
  /** Bumped on every navigation so a screen can key on "this visit". */
  visit = $state(0)
  /** Which way the last move went — App.svelte picks the animation from it. */
  direction = $state<'push' | 'pop' | 'none'>('none')
  /** 0…1 while an edge-swipe drags the top screen right; 0 when not dragging. */
  drag = $state(0)
  dragging = $state(false)
  /** A push or pop is still animating (set with each move, cleared SCREEN_MS later). */
  settling = $state(false)
  private settleTimer: ReturnType<typeof setTimeout> | null = null
  /** Layers are in motion: a finger is dragging or a move has not settled. Lists hold still while it is true. */
  get moving(): boolean {
    return this.dragging || this.settling
  }
  /**
   * The screen a back popped is still sliding off. Back input during that
   * outro — a second tap, an edge-swipe starting — is ignored, as a navigation
   * controller does, or it would pop the screen just revealed as well. Set by
   * `back()`, cleared by `left()` when the outro ends (screenOut knows how long
   * it really takes: shorter after a swipe, nothing under reduced motion), or
   * by the fallback timer if no screen animates out.
   */
  leaving = $state(false)
  private leavingTimer: ReturnType<typeof setTimeout> | null = null
  /** The popped screen is gone (or will be in `after` ms): back is accepted again. */
  left = (after = 0): void => {
    if (this.leavingTimer) clearTimeout(this.leavingTimer)
    this.leavingTimer = null
    if (after > 0) { this.leavingTimer = setTimeout(() => this.left(), after); return }
    this.leaving = false
  }
  private began(): void {
    this.settling = true
    if (this.settleTimer) clearTimeout(this.settleTimer)
    this.settleTimer = setTimeout(() => { this.settling = false; this.settleTimer = null }, SCREEN_MS + 40)
  }
  /** Scroll offset each list had when it was last left, keyed by tab. */
  scroll = $state<Record<string, number>>({})

  get top(): Entry | undefined {
    return this.stack.at(-1)
  }
  get depth(): number {
    return this.stack.length
  }

  push = (route: Route): void => { this.direction = 'push'; this.stack = [...this.stack, entry(route)]; this.visit++; this.began() }
  /** Swap the top route for a fresh entry (re-opening the note already on top at a new offset/mode). */
  replace = (route: Route): void => { this.direction = 'push'; this.stack = [...this.stack.slice(0, -1), entry(route)]; this.visit++; this.began() }
  back = (): void => {
    if (!this.stack.length || this.leaving) return
    this.direction = 'pop'
    this.stack = this.stack.slice(0, -1)
    this.visit++
    this.began()
    this.leaving = true
    this.left(SCREEN_MS + 40)
  }
  /** Show a tab with nothing pushed over it. */
  goTab = (tab: Tab): void => {
    this.direction = this.stack.length ? 'pop' : 'none'
    if (this.stack.length) this.began()
    this.tab = tab
    this.stack = []
    this.visit++
  }

  openNote = (id: string, offset?: number, options?: { mode?: 'read' | 'live'; focusBody?: boolean }): void => {
    const route: Route = { kind: 'note', id, offset, ...options }
    const top = this.top
    // A note opened from another note stacks on it, so back returns to the
    // note you came from (page 1 → page 2 → back = page 1), like iOS. Only
    // the note already on top is never stacked twice: with nothing new to
    // say it is a no-op, and with an offset/mode/focus it is re-dispatched.
    if (top?.kind === 'note' && top.id === id) {
      if (offset !== undefined || options) this.replace(route)
      return
    }
    this.push(route)
  }

  rememberScroll = (key: string, offset: number): void => { this.scroll[key] = offset }
  takeScroll = (key: string): number => this.scroll[key] ?? 0
}

export const nav = new Nav()

const TAB_FOR_VIEW: Partial<Record<View, Tab>> = { notes: 'notes', files: 'notes', hnotes: 'hnotes' }

export const navigator: Navigator = {
  showView: (view) => { const tab = TAB_FOR_VIEW[view]; if (tab) nav.goTab(tab) },
  openEntity: (type: EntityType, id: string) => {
    if (type === 'note') nav.openNote(id)
    else if (type === 'file') nav.push({ kind: 'file', id })
    else if (type === 'hnote') nav.push({ kind: 'hnote', id })
  },
}
