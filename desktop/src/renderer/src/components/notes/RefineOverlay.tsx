import { useEffect, useRef } from 'react'
import { Sparkles, Undo2, X } from 'lucide-react'
import { refineNeedsCheck, REFINE_MODEL_NAME } from '@notes-engine/refine'
import { refineManager, useRefine } from '../../lib/refine/manager'
import { mountRefinePreview, refineSummary, refineThemeVars, type RefinePreview } from './refinePreview'
import './refine.css'

/**
 * WAB-248: one note's refine, over its editor. While it works: the aurora
 * edge, the shimmering original while Gemma loads, the refined markdown
 * streaming in. When it is done the result is already in the note (the
 * parent applies it, editable at once) and all that is left is a small
 * "Refined · Revert" bar. The refine lives in the RefineManager, so it keeps
 * running when the pane shows another note.
 */
export function RefineOverlay({ noteId, theme, onRevert }: { noteId: string; theme: 'dark' | 'light'; onRevert: () => void }) {
  const job = useRefine().jobs[noteId]
  const host = useRef<HTMLDivElement>(null)
  const preview = useRef<RefinePreview | null>(null)
  const phase = job?.state.phase
  const working = phase === 'queued' || phase === 'loading' || phase === 'refining' || phase === 'review'
  const output = job && (job.state.phase === 'refining' || job.state.phase === 'review') ? job.state.output : undefined
  const dismiss = () => refineManager.dismiss(noteId)

  useEffect(() => {
    if (output === undefined || !host.current) return
    preview.current ??= mountRefinePreview(host.current)
    preview.current.set(output, phase === 'refining')
  }, [output, phase])
  useEffect(() => { if (!working && preview.current) { preview.current.destroy(); preview.current = null } }, [working])
  useEffect(() => () => { preview.current?.destroy(); preview.current = null }, [])
  useEffect(() => {
    if (!job || !working) return
    const onKey = (event: KeyboardEvent) => { if (event.key === 'Escape') { event.preventDefault(); dismiss() } }
    window.addEventListener('keydown', onKey, true)
    return () => window.removeEventListener('keydown', onKey, true)
  }, [job, working])

  if (!job) return null
  const { state } = job
  if (state.phase === 'applied') {
    const check = refineNeedsCheck(state.report)
    return <div className={'refine-review refine-done' + (check ? ' is-warning' : '')} role="group" aria-label="Refined">
      <p title={check ? refineSummary(state.report) : undefined}><Sparkles size={13} /><b>Refined</b></p>
      <button onClick={onRevert}><Undo2 size={13} />Revert</button>
      <button className="refine-done-close" aria-label="Close" onClick={dismiss}><X size={13} /></button>
    </div>
  }
  return <div className="refine-overlay" data-phase={state.phase} role="region" aria-label="Refine note" aria-busy={working}>
    {(state.phase === 'queued' || state.phase === 'loading' || state.phase === 'refining') && <div className="refine-pill" role="status"><Sparkles size={13} /><span>{state.phase === 'queued' ? 'Waiting for another refine to finish…' : state.phase === 'loading' ? state.text : `Refining with ${REFINE_MODEL_NAME}…`}</span></div>}
    {(state.phase === 'queued' || state.phase === 'loading') && <div className="refine-original" aria-hidden>{job.source}</div>}
    <div ref={host} hidden={output === undefined} className={'refine-preview notes-surface notes-theme-' + theme} data-mode="read" style={refineThemeVars(theme) as React.CSSProperties} />
    {state.phase === 'error' && <div className="refine-review is-warning" role="alert">
      <p>Refine failed: {state.message}</p>
      <button onClick={dismiss}>Close</button>
    </div>}
  </div>
}
