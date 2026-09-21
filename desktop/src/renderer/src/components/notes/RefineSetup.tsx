import { useEffect, useRef, useState } from 'react'
import { Check, Lock, Settings, Sparkles } from 'lucide-react'
import { toast } from 'sonner'
import { describeModel, REFINE_MODEL_NAME, REFINE_MODEL_SIZE } from '@notes-engine/refine'
import { useAppState } from '../../lib/appState'
import { FORCE_ONBOARDING_KEY, ONBOARDED_KEY, refineManager, useRefine } from '../../lib/refine/manager'
import './refine.css'

const read = (key: string) => { try { return localStorage.getItem(key) } catch { return null } }

/**
 * WAB-248: app-level refine services. First-launch onboarding: the first time
 * the app opens without the refine model, a full-window welcome asks to
 * download it (one-time; "Skip for now" is remembered and Settings keeps the
 * button). And a refine that finishes in the background says so with a toast.
 */
export function RefineSetup() {
  const { model, jobs } = useRefine()
  const { activeView, selectedByView } = useAppState()
  const [open, setOpen] = useState(false)
  const phases = useRef(new Map<string, string>())

  useEffect(() => {
    void refineManager.checkModel().then(() => {
      const prompt = !window.twozeroHeadless || read(FORCE_ONBOARDING_KEY) === '1'
      if (prompt && refineManager.snapshot.model.state === 'missing' && read(ONBOARDED_KEY) !== '1') setOpen(true)
    })
  }, [])

  useEffect(() => {
    for (const job of Object.values(jobs)) {
      const before = phases.current.get(job.noteId)
      phases.current.set(job.noteId, job.state.phase)
      if (before === job.state.phase || (job.state.phase !== 'review' && job.state.phase !== 'error')) continue
      if (activeView === 'notes' && selectedByView.notes === job.noteId) continue
      if (job.state.phase === 'review') toast.success(`Refined “${job.title || 'Untitled'}” — open the note to review it`)
      else toast.error(`Refine of “${job.title || 'Untitled'}” failed`)
    }
    for (const id of phases.current.keys()) if (!jobs[id]) phases.current.delete(id)
  }, [jobs])

  const finish = () => { try { localStorage.setItem(ONBOARDED_KEY, '1') } catch { /* best-effort */ } setOpen(false) }
  if (!open) return null
  const percent = model.state === 'installing' ? Math.round(model.progress * 100) : 0
  return <div className="refine-onboarding" role="dialog" aria-modal="true" aria-labelledby="refine-onboarding-title">
    <div className="refine-onboarding-card">
      <div className="refine-onboarding-mark"><Sparkles size={26} /></div>
      <p className="refine-onboarding-eyebrow">Welcome to TwoZero</p>
      <h1 id="refine-onboarding-title">Set up Refine</h1>
      <p className="refine-onboarding-lede">Refine turns a quick brain-dump into an organized note — topics, sub-ideas, lists and to-dos — and fixes spelling and grammar along the way.</p>
      <ul className="refine-onboarding-points">
        <li><Lock size={14} /><span>Runs privately on this device with {REFINE_MODEL_NAME} by Google — your notes never leave it.</span></li>
        <li><Sparkles size={14} /><span>One-time {REFINE_MODEL_SIZE} download, then it works offline.</span></li>
        <li><Settings size={14} /><span>Install or remove it any time in Settings → Local AI.</span></li>
      </ul>
      {model.state === 'installing' && <div className="refine-progress" role="progressbar" aria-label="Model download" aria-valuemin={0} aria-valuemax={100} aria-valuenow={percent}><i style={{ width: percent + '%' }} /></div>}
      <p className={'refine-onboarding-status' + (model.state === 'error' ? ' is-error' : '')} role="status">{model.state === 'ready' && <Check size={13} />}{describeModel(model)}</p>
      <div className="refine-onboarding-actions">
        {model.state === 'ready' ? <button className="is-primary" onClick={finish}>Get started</button>
          : model.state === 'installing' ? <button onClick={finish}>Continue while it downloads</button>
          : <><button onClick={finish}>Skip for now</button><button className="is-primary" onClick={() => void refineManager.install().catch(() => {})}>{model.state === 'error' ? 'Try again' : `Download (${REFINE_MODEL_SIZE})`}</button></>}
      </div>
    </div>
  </div>
}

/** Settings → Local AI: the refine model's install state, with Install and Remove. */
export function RefineModelSetting() {
  const { model } = useRefine()
  const [removing, setRemoving] = useState(false)
  useEffect(() => { void refineManager.checkModel() }, [])
  const percent = model.state === 'installing' ? Math.round(model.progress * 100) : 0
  return <div className="flex flex-col gap-3 rounded-lg border border-neutral-800 bg-neutral-900 p-4">
    <div className="flex items-center justify-between gap-4">
      <div>
        <p className="text-sm font-medium text-neutral-200">Refine model</p>
        <p className="text-xs text-neutral-500">{REFINE_MODEL_NAME} ({REFINE_MODEL_SIZE}) runs on this device with WebGPU — your notes never leave it. The ✦ Refine button uses it to organize a note into headings and lists and fix spelling and grammar.</p>
      </div>
      {model.state === 'ready'
        ? <button disabled={removing} onClick={() => { setRemoving(true); void refineManager.remove().finally(() => setRemoving(false)) }} className="shrink-0 rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-red-900/40 hover:text-red-300 transition-colors">{removing ? 'Removing…' : 'Remove'}</button>
        : model.state !== 'installing' && model.state !== 'checking' && <button onClick={() => void refineManager.install().catch(() => {})} className="shrink-0 rounded-md bg-neutral-800 px-2.5 py-1 text-xs text-neutral-300 hover:bg-neutral-700 transition-colors">{model.state === 'error' ? 'Try again' : 'Install'}</button>}
    </div>
    {model.state === 'installing' && <div className="refine-progress" role="progressbar" aria-label="Model download" aria-valuemin={0} aria-valuemax={100} aria-valuenow={percent}><i style={{ width: percent + '%' }} /></div>}
    <p className={'text-xs ' + (model.state === 'error' ? 'text-red-300' : 'text-neutral-500')} role="status" aria-label="Refine model status">{describeModel(model)}</p>
  </div>
}
