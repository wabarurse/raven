import { useEffect } from 'react'
import { Sparkles, Undo2, X } from 'lucide-react'
import { refineNeedsCheck, REFINE_MODEL_NAME } from '@notes-engine/refine'
import { refineManager, useRefine } from '../../lib/refine/manager'
import { refineSummary } from './refinePreview'
import './refine.css'

/**
 * WAB-248: what a note's refine shows — a pill while it works (the text
 * itself shimmers in place, see refineHighlight), then "Refined · Revert"
 * once the result is in the note, or the error if it failed. The refine lives
 * in the RefineManager, so it keeps running when the pane shows another note.
 */
export function RefineOverlay({ noteId, onRevert }: { noteId: string; onRevert: () => void }) {
  const job = useRefine().jobs[noteId]
  const phase = job?.state.phase
  const working = phase === 'queued' || phase === 'loading' || phase === 'refining' || phase === 'review'
  const dismiss = () => refineManager.dismiss(noteId)

  useEffect(() => {
    if (!job || !working) return
    const onKey = (event: KeyboardEvent) => { if (event.key === 'Escape') { event.preventDefault(); dismiss() } }
    window.addEventListener('keydown', onKey, true)
    return () => window.removeEventListener('keydown', onKey, true)
  }, [job, working])

  if (!job) return null
  const { state } = job
  if (working) return <div className="refine-pill" role="status" data-phase={state.phase}>
    <Sparkles size={13} />
    <span>{state.phase === 'queued' ? 'Waiting for another refine to finish…' : state.phase === 'loading' ? state.text : `Refining with ${REFINE_MODEL_NAME}…`}</span>
    <button aria-label="Cancel refine" onClick={dismiss}><X size={13} /></button>
  </div>
  if (state.phase === 'applied') {
    const check = refineNeedsCheck(state.report)
    return <div className={'refine-review refine-done' + (check ? ' is-warning' : '')} role="group" aria-label="Refined">
      <p title={check ? refineSummary(state.report) : undefined}><Sparkles size={13} /><b>Refined</b></p>
      <button onClick={onRevert}><Undo2 size={13} />Revert</button>
      <button className="refine-done-close" aria-label="Close" onClick={dismiss}><X size={13} /></button>
    </div>
  }
  if (state.phase === 'error') return <div className="refine-review is-warning" role="alert">
    <p>{state.message}</p>
    <button onClick={dismiss}>Close</button>
  </div>
  return null
}
