// WAB-248: the app's refine engine for the Svelte UI — one RefineManager
// (whether the model is set up + the background queue of refines) over the
// bridge's model, mirrored into reactive state for the note panes and
// Settings. Apps without a refine model (mobile) get none of it.
import { lazyModel, RefineManager, type RefineSnapshot } from '@notes-engine/refine'
import { app } from './appState.svelte'
import { platform } from './platform'
import { toast } from './toast.svelte'

class RefineView {
  snapshot = $state.raw<RefineSnapshot>({ model: { state: 'checking' }, jobs: {} })
}

export const refineView = new RefineView()

let manager: RefineManager | undefined

/** The refine engine, or undefined when this app has no refine model. */
export function refineManager(): RefineManager | undefined {
  if (manager) return manager
  const bridge = platform()
  if (!bridge.refine) return undefined
  manager = new RefineManager(lazyModel(() => bridge.refine!.model()))
  manager.subscribe((snapshot) => (refineView.snapshot = snapshot))
  return manager
}

/** Settings → Refine: save the API key, then check it (the manager's install) so the status says whether it works. */
export async function saveRefineApiKey(key: string): Promise<void> {
  const refine = refineManager()
  if (!refine) return
  await platform().refine!.setApiKey(key)
  await refine.install()
}

/**
 * At startup: learn whether the model is set up. While running, say when a
 * refine that finished in the background is waiting for review.
 */
export async function startRefineServices(): Promise<void> {
  const refine = refineManager()
  if (!refine) return
  const phases = new Map<string, string>()
  refine.subscribe((snapshot) => {
    for (const job of Object.values(snapshot.jobs)) {
      const before = phases.get(job.noteId)
      phases.set(job.noteId, job.state.phase)
      if (before === job.state.phase || (job.state.phase !== 'review' && job.state.phase !== 'error')) continue
      const onScreen = app.activeView === 'notes' && app.selectedByView.notes === job.noteId
      if (onScreen) continue
      if (job.state.phase === 'review') toast.success(`Refined “${job.title || 'Untitled'}” — it’s in the note`)
      else toast.error(`Refine of “${job.title || 'Untitled'}” failed`)
    }
    for (const id of phases.keys()) if (!snapshot.jobs[id]) phases.delete(id)
  })
  await refine.checkModel()
}
