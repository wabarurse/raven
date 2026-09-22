// WAB-248: v1's one refine engine — the model's install state and the
// background queue of refines — shared by the note panes, Settings and the
// first-run prompt (components/notes/RefineSetup.tsx).
import { useSyncExternalStore } from 'react'
import { lazyModel, RefineManager, type RefineSnapshot } from '@notes-engine/refine'
import { refineModel } from './webLlmModel'

/** Set once the user answered the first-run prompt (installed or "Not now"); Settings still offers it. */
export const ONBOARDED_KEY = 'twozero.refine.onboarded'
/** Headless runs (e2e) never show the prompt unless a spec sets this to "1". */
export const FORCE_ONBOARDING_KEY = 'twozero.refine.forceOnboarding'

export const refineManager = new RefineManager(lazyModel(refineModel))

export function useRefine(): RefineSnapshot {
  return useSyncExternalStore((listener) => refineManager.subscribe(listener), () => refineManager.snapshot)
}
