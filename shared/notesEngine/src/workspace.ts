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
