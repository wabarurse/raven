// shared/notesEngine/src/workspace.ts — state + action → state. A script starts from a stored
// blob (or nothing) and applies actions; the state after every step is the expectation, with the
// split pane the desktop keeps next to the workspace threaded through the `split` steps.
import { GRAPH_TAB, closeNote, hnoteTab, openNote, parseWorkspace, reorderTab, splitFromTab, tabEntityId, tabKind, travelNote, type NotesWorkspace } from '../../shared/notesEngine/src/workspace'

type Action = string[]
type Cases = { scripts: { name: string; start?: string; steps: Action[] }[]; parse: (string | null)[]; tabs: string[] }

const dump = (ws: NotesWorkspace) => ({ tabs: ws.tabs, active: ws.active ?? null, back: ws.back, forward: ws.forward })

export function workspace(cases: Cases): unknown {
  return {
    graphTab: GRAPH_TAB,
    scripts: cases.scripts.map(({ name, start, steps }) => {
      let ws = parseWorkspace(start ?? null)
      let split: string | undefined
      const started = dump(ws)
      return {
        name,
        start: start ?? null,
        started,
        steps: steps.map(action => {
          const [verb, id, target, side] = action
          if (verb === 'open') ws = openNote(ws, id)
          else if (verb === 'back' || verb === 'forward') ws = travelNote(ws, verb)
          else if (verb === 'close') ws = closeNote(ws, id)
          else if (verb === 'reorder') ws = side ? reorderTab(ws, id, target, side as 'before' | 'after') : reorderTab(ws, id, target)
          else if (verb === 'split') ({ workspace: ws, split } = splitFromTab(ws, id, split))
          else if (verb === 'unsplit') split = undefined
          else throw new Error(`workspace: unknown action ${verb}`)
          return { action, workspace: dump(ws), split: split ?? null, stored: JSON.parse(JSON.stringify(ws)) }
        }),
      }
    }),
    parse: cases.parse.map(raw => ({ raw, result: dump(parseWorkspace(raw)) })),
    tabs: cases.tabs.map(id => ({ id, kind: tabKind(id), entity: tabEntityId(id), hnote: hnoteTab(id) })),
  }
}
