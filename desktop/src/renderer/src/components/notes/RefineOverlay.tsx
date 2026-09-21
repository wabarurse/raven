import { useEffect, useRef } from 'react'
import { Sparkles } from 'lucide-react'
import { refineNeedsCheck, REFINE_MODEL_NAME } from '@notes-engine/refine'
import { refineManager, useRefine } from '../../lib/refine/manager'
import { mountRefinePreview, refineSummary, refineThemeVars, type RefinePreview } from './refinePreview'
import './refine.css'

/**
 * WAB-248: covers one note's editor while its refine runs — the aurora edge,
 * the shimmering original while Gemma loads, the refined markdown streaming
 * in, then Keep / Discard. The refine lives in the RefineManager, so it keeps
 * running when the pane shows another note; coming back shows wherever it
 * got to. The note itself is only touched by Keep.
 */
export function RefineOverlay({ noteId, theme, current, onKeep }: { noteId: string; theme: 'dark' | 'light'; current: string; onKeep: (markdown: string) => void }) {
  const job = useRefine().jobs[noteId]
  const host = useRef<HTMLDivElement>(null)
  const preview = useRef<RefinePreview | null>(null)
  const keep = useRef<HTMLButtonElement>(null)
  const phase = job?.state.phase
  const output = job && (job.state.phase === 'refining' || job.state.phase === 'review') ? job.state.output : undefined
  const dismiss = () => refineManager.dismiss(noteId)

  useEffect(() => {
    if (output === undefined || !host.current) return
    preview.current ??= mountRefinePreview(host.current)
    preview.current.set(output, phase === 'refining')
  }, [output, phase])
  useEffect(() => () => { preview.current?.destroy(); preview.current = null }, [])
  useEffect(() => { if (phase === 'review') keep.current?.focus() }, [phase])
  useEffect(() => {
    if (!job) return
    const onKey = (event: KeyboardEvent) => {
      if (event.key === 'Escape') { event.preventDefault(); dismiss() }
      else if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && job.state.phase === 'review') { event.preventDefault(); onKeep(job.state.output) }
    }
    window.addEventListener('keydown', onKey, true)
    return () => window.removeEventListener('keydown', onKey, true)
  }, [job, onKeep])

  if (!job) return null
  const { state } = job
  const busy = state.phase === 'queued' || state.phase === 'loading' || state.phase === 'refining'
  const changed = state.phase === 'review' && current !== job.source
  return <div className="refine-overlay" data-phase={state.phase} role="region" aria-label="Refine note" aria-busy={busy}>
    {busy && <>
      <div className="refine-pill" role="status"><Sparkles size={13} /><span>{state.phase === 'queued' ? 'Waiting for another refine to finish…' : state.phase === 'loading' ? state.text : `Refining with ${REFINE_MODEL_NAME}…`}</span></div>
      <p className="refine-hint">Keeps going in the background — switch notes any time.</p>
    </>}
    {(state.phase === 'queued' || state.phase === 'loading') && <div className="refine-original" aria-hidden>{job.source}</div>}
    <div ref={host} hidden={output === undefined} className={'refine-preview notes-surface notes-theme-' + theme} data-mode="read" style={refineThemeVars(theme) as React.CSSProperties} />
    {state.phase === 'review' && <div className={'refine-review' + (changed || refineNeedsCheck(state.report) ? ' is-warning' : '')} role="group" aria-label="Review refined note">
      <p><b>Refined</b> · {changed ? 'The note changed while refining — Keep replaces those edits' : refineSummary(state.report)}</p>
      <button onClick={dismiss}>Discard</button>
      <button ref={keep} className="is-primary" onClick={() => onKeep(state.output)}>Keep</button>
    </div>}
    {state.phase === 'error' && <div className="refine-review is-warning" role="alert">
      <p>Refine failed: {state.message}</p>
      <button onClick={dismiss}>Close</button>
    </div>}
  </div>
}
