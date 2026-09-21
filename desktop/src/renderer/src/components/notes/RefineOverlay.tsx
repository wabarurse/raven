import { useEffect, useRef, useSyncExternalStore } from 'react'
import { Sparkles } from 'lucide-react'
import { refineNeedsCheck, type RefineSession } from '@notes-engine/refine'
import { mountRefinePreview, refineSummary, refineThemeVars, type RefinePreview } from './refinePreview'
import './refine.css'

/**
 * WAB-248: covers one note's editor while the local model refines it — the
 * aurora edge, the shimmering original while Gemma loads, the refined markdown
 * streaming in, then Keep / Discard. The note itself is only touched by Keep.
 */
export function RefineOverlay({ session, original, theme, onKeep }: { session: RefineSession; original: string; theme: 'dark' | 'light'; onKeep: (markdown: string) => void }) {
  const state = useSyncExternalStore(listener => session.subscribe(listener), () => session.state)
  const host = useRef<HTMLDivElement>(null)
  const preview = useRef<RefinePreview | null>(null)
  const keep = useRef<HTMLButtonElement>(null)
  const output = state.phase === 'refining' || state.phase === 'review' ? state.output : undefined

  useEffect(() => {
    if (output === undefined || !host.current) return
    preview.current ??= mountRefinePreview(host.current)
    preview.current.set(output, state.phase === 'refining')
  }, [output, state.phase])
  useEffect(() => () => { preview.current?.destroy(); preview.current = null }, [])
  useEffect(() => { if (state.phase === 'review') keep.current?.focus() }, [state.phase])
  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      if (event.key === 'Escape') { event.preventDefault(); session.dismiss() }
      else if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && session.state.phase === 'review') { event.preventDefault(); onKeep(session.state.output) }
    }
    window.addEventListener('keydown', onKey, true)
    return () => window.removeEventListener('keydown', onKey, true)
  }, [session, onKeep])

  if (state.phase === 'idle') return null
  const warning = state.phase === 'review' && refineNeedsCheck(state.report)
  return <div className="refine-overlay" data-phase={state.phase} role="region" aria-label="Refine note" aria-busy={state.phase === 'loading' || state.phase === 'refining'}>
    {(state.phase === 'loading' || state.phase === 'refining') && <div className="refine-pill" role="status"><Sparkles size={13} /><span>{state.phase === 'loading' ? state.text : 'Refining with Gemma…'}</span></div>}
    {state.phase === 'loading' && <div className="refine-original" aria-hidden>{original}</div>}
    <div ref={host} hidden={output === undefined} className={'refine-preview notes-surface notes-theme-' + theme} data-mode="read" style={refineThemeVars(theme) as React.CSSProperties} />
    {state.phase === 'review' && <div className={'refine-review' + (warning ? ' is-warning' : '')} role="group" aria-label="Review refined note">
      <p><b>Refined</b> · {refineSummary(state.report)}</p>
      <button onClick={() => session.dismiss()}>Discard</button>
      <button ref={keep} className="is-primary" onClick={() => onKeep(state.output)}>Keep</button>
    </div>}
    {state.phase === 'error' && <div className="refine-review is-warning" role="alert">
      <p>Refine failed: {state.message}</p>
      <button onClick={() => session.dismiss()}>Close</button>
    </div>}
  </div>
}
