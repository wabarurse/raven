// WAB-248: the app's refine engine for the Svelte UI — one RefineManager
// (model install state + the background queue of refines) over the bridge's
// model, mirrored into reactive state for the note panes, Settings and the
// first-run prompt. Apps without a refine model (mobile) get none of it.
import { canRunRefineModel, GEMMA_2B, lazyModel, recommendRefineModel, RefineManager, refineModelById, REFINE_MODELS, type RefineModelSpec, type RefineSnapshot } from '@notes-engine/refine'
import { app } from './appState.svelte'
import { platform } from './platform'
import { readString, writeString } from './storage'
import { toast } from './toast.svelte'

/** Set once the user answered the first-run prompt (installed or "Not now"); Settings still offers it. */
export const ONBOARDED_KEY = 'twozero.refine.onboarded'
/** Headless runs (e2e) never show the prompt unless a spec sets this to "1". */
export const FORCE_ONBOARDING_KEY = 'twozero.refine.forceOnboarding'
/** The Gemma the user chose (onboarding / Settings). */
export const MODEL_KEY = 'twozero.refine.model'

class RefineView {
  snapshot = $state.raw<RefineSnapshot>({ spec: GEMMA_2B, model: { state: 'checking' }, jobs: {} })
  /** The first-run onboarding (choose + download the model) is showing. */
  onboarding = $state(false)
  /** Installed memory in GB (0 = unknown) and the model that suits it. */
  memoryGB = $state(0)
  recommended = $state<RefineModelSpec>(GEMMA_2B)
}

export const refineView = new RefineView()

let manager: RefineManager | undefined

/** The refine engine, or undefined when this app has no local model. */
export function refineManager(): RefineManager | undefined {
  if (manager) return manager
  const bridge = platform()
  if (!bridge.refineModel) return undefined
  manager = new RefineManager(lazyModel(() => bridge.refineModel!()))
  manager.subscribe((snapshot) => (refineView.snapshot = snapshot))
  return manager
}

/**
 * At startup: learn whether the model is installed and, the first time the app
 * opens without it, ask to install it. While running, say when a refine that
 * finished in the background is waiting for review.
 */
export async function startRefineServices(options: { headless?: boolean; memoryGB?: number } = {}): Promise<void> {
  const refine = refineManager()
  if (!refine) return
  refineView.memoryGB = options.memoryGB ?? 0
  refineView.recommended = recommendRefineModel({ memoryGB: options.memoryGB })
  // The user's choice; else a model already on disk (an update must not start a surprise download); else the recommendation.
  const saved = refineModelById(readString(MODEL_KEY))
  const bridge = platform().refineModel!()
  let onDisk: RefineModelSpec | undefined
  if (!saved) for (const m of [...REFINE_MODELS].reverse()) if (!onDisk && await bridge.isInstalled(m).catch(() => false)) onDisk = m
  await refine.select(saved ?? onDisk ?? refineView.recommended)
  const phases = new Map<string, string>()
  refine.subscribe((snapshot) => {
    for (const job of Object.values(snapshot.jobs)) {
      const before = phases.get(job.noteId)
      phases.set(job.noteId, job.state.phase)
      if (before === job.state.phase || (job.state.phase !== 'review' && job.state.phase !== 'error')) continue
      const onScreen = app.activeView === 'notes' && app.selectedByView.notes === job.noteId
      if (onScreen) continue
      if (job.state.phase === 'review') toast.success(`Refined “${job.title || 'Untitled'}” — open the note to review it`)
      else toast.error(`Refine of “${job.title || 'Untitled'}” failed`)
    }
    for (const id of phases.keys()) if (!snapshot.jobs[id]) phases.delete(id)
  })
  await refine.checkModel()
  const prompt = !options.headless || readString(FORCE_ONBOARDING_KEY) === '1'
  if (prompt && refine.snapshot.model.state === 'missing' && readString(ONBOARDED_KEY) !== '1') refineView.onboarding = true
}

/** Pick the model Refine uses (onboarding, Settings); remembered on this device. */
export function chooseRefineModel(spec: RefineModelSpec): void {
  if (!canRunRefineModel(spec, refineView.memoryGB)) return
  writeString(MODEL_KEY, spec.id)
  void refineManager()?.select(spec)
}

/** Close the first-run prompt for good (Settings keeps the install button). */
export function finishOnboarding(): void {
  writeString(ONBOARDED_KEY, '1')
  refineView.onboarding = false
}
