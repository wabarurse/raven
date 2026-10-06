export type NotesWorkspace = { tabs: string[]; active?: string; back: string[]; forward: string[] }
export const emptyWorkspace = (): NotesWorkspace => ({ tabs: [], back: [], forward: [] })
export function openNote(workspace: NotesWorkspace, id: string): NotesWorkspace {
  if (id === workspace.active) return workspace
  return { tabs: workspace.tabs.includes(id) ? workspace.tabs : [...workspace.tabs, id], active: id, back: workspace.active ? [...workspace.back, workspace.active].slice(-100) : workspace.back, forward: [] }
}
export function travelNote(workspace: NotesWorkspace, direction: 'back' | 'forward'): NotesWorkspace {
  const origin = workspace[direction], id = origin.at(-1)
  if (!id) return workspace
  return { ...workspace, active: id, tabs: workspace.tabs.includes(id) ? workspace.tabs : [...workspace.tabs, id], [direction]: origin.slice(0, -1), [direction === 'back' ? 'forward' : 'back']: workspace.active ? [...workspace[direction === 'back' ? 'forward' : 'back'], workspace.active] : workspace[direction === 'back' ? 'forward' : 'back'] }
}
export function closeNote(workspace: NotesWorkspace, id: string): NotesWorkspace {
  const tabs = workspace.tabs.filter(tab => tab !== id)
  return { tabs, active: workspace.active === id ? tabs.at(-1) : workspace.active, back: workspace.back.filter(tab => tab !== id), forward: workspace.forward.filter(tab => tab !== id) }
}
export function parseWorkspace(raw: string | null): NotesWorkspace {
  try {
    const value = JSON.parse(raw ?? 'null')
    if (!value || !Array.isArray(value.tabs)) return emptyWorkspace()
    return { tabs: [...new Set<string>(value.tabs.filter((v: unknown) => typeof v === 'string'))], active: typeof value.active === 'string' ? value.active : undefined, back: Array.isArray(value.back) ? value.back.filter((v: unknown) => typeof v === 'string') : [], forward: Array.isArray(value.forward) ? value.forward.filter((v: unknown) => typeof v === 'string') : [] }
  } catch { return emptyWorkspace() }
}
/** Move tab `id` next to tab `target` (drag a tab onto another tab). Unknown ids leave the workspace untouched. */
export function reorderTab(workspace: NotesWorkspace, id: string, target: string, side: 'before' | 'after' = 'before'): NotesWorkspace {
  if (id === target || !workspace.tabs.includes(id) || !workspace.tabs.includes(target)) return workspace
  const tabs = workspace.tabs.filter(tab => tab !== id)
  tabs.splice(tabs.indexOf(target) + (side === 'after' ? 1 : 0), 0, id)
  return { ...workspace, tabs }
}
/** Drop tab `id` onto the editor: it opens in the split pane. Dragging the active tab there hands the
 *  main pane to the note already split (a swap) or to the nearest tab, so both panes stay distinct. */
export function splitFromTab(workspace: NotesWorkspace, id: string, split?: string): { workspace: NotesWorkspace; split?: string } {
  if (!workspace.tabs.includes(id) || workspace.tabs.length < 2 || id === split) return { workspace, split }
  if (id !== workspace.active) return { workspace, split: id }
  const at = workspace.tabs.indexOf(id)
  const next = split && workspace.tabs.includes(split) ? split : workspace.tabs[at - 1] ?? workspace.tabs[at + 1]
  return { workspace: openNote(workspace, next), split: id }
}

// One tab strip for every kind of item (2026-10-06): a note tab is its bare
// id (stored workspaces keep working), a handwritten note is `hnote:<id>`,
// and the graph is the single `graph` tab. The functions above are id-agnostic.
export type TabKind = 'note' | 'hnote' | 'graph'
export const GRAPH_TAB = 'graph'
export const hnoteTab = (id: string): string => 'hnote:' + id
export const tabKind = (id: string): TabKind => id === GRAPH_TAB ? 'graph' : id.startsWith('hnote:') ? 'hnote' : 'note'
/** The entity behind a tab: the note or handwritten-note id; `graph` for the graph. */
export const tabEntityId = (id: string): string => tabKind(id) === 'hnote' ? id.slice('hnote:'.length) : id
