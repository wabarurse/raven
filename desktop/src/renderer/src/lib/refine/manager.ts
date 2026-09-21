// WAB-248: v1's one refine engine — the chosen Gemma's install state and the
// background queue of refines — shared by the note panes, Settings and the
// first-launch onboarding (components/notes/RefineSetup.tsx).
import { useSyncExternalStore } from 'react'
import { canRunRefineModel, lazyModel, recommendRefineModel, RefineManager, refineModelById, REFINE_MODELS, type RefineModelSpec, type RefineSnapshot } from '@notes-engine/refine'
import { refineModel } from './webLlmModel'

/** Set once the user answered the first-run prompt (installed or "Skip for now"); Settings still offers it. */
export const ONBOARDED_KEY = 'twozero.refine.onboarded'
/** Headless runs (e2e) never show the prompt unless a spec sets this to "1". */
export const FORCE_ONBOARDING_KEY = 'twozero.refine.forceOnboarding'
/** The Gemma the user chose (onboarding / Settings). */
export const MODEL_KEY = 'twozero.refine.model'

export const refineManager = new RefineManager(lazyModel(refineModel))

/** Installed memory in GB (preload; 0 = unknown) and the Gemma that suits it. */
export const deviceMemoryGB = (): number => window.twozeroMemoryGB ?? 0
export const recommendedModel = (): RefineModelSpec => recommendRefineModel({ memoryGB: deviceMemoryGB() })

const read = (key: string) => { try { return localStorage.getItem(key) } catch { return null } }
const write = (key: string, value: string) => { try { localStorage.setItem(key, value) } catch { /* best-effort */ } }

/** At startup: the user's choice; else a model already on disk (an update must not start a surprise download); else the recommendation. */
export async function selectStartupModel(): Promise<void> {
  const saved = refineModelById(read(MODEL_KEY))
  let onDisk: RefineModelSpec | undefined
  if (!saved) for (const m of [...REFINE_MODELS].reverse()) if (!onDisk && await refineModel().isInstalled(m).catch(() => false)) onDisk = m
  await refineManager.select(saved ?? onDisk ?? recommendedModel())
  await refineManager.checkModel()
}

/** Pick the model Refine uses (onboarding, Settings); remembered on this device. */
export function chooseRefineModel(spec: RefineModelSpec): void {
  if (!canRunRefineModel(spec, deviceMemoryGB())) return
  write(MODEL_KEY, spec.id)
  void refineManager.select(spec)
}

export function useRefine(): RefineSnapshot {
  return useSyncExternalStore((listener) => refineManager.subscribe(listener), () => refineManager.snapshot)
}
