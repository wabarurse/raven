import { useRef } from 'react'

export function PaneResizeHandle({ label, value, onChange, min = 220, max = 480, reverse = false, percentage = false }: {
  label: string; value: number; onChange: (value: number) => void; min?: number; max?: number; reverse?: boolean; percentage?: boolean
}) {
  const drag = useRef<{ x: number; value: number } | null>(null)
  const update = (next: number) => onChange(Math.round(Math.max(min, Math.min(max, next))))
  return <div role="separator" aria-label={label} aria-orientation="vertical" aria-valuenow={value} aria-valuemin={min} aria-valuemax={max} tabIndex={0} className="knowledge-resizer"
    onPointerDown={event => { event.preventDefault(); drag.current = { x: event.clientX, value }; event.currentTarget.setPointerCapture(event.pointerId) }}
    onPointerMove={event => { if (drag.current) { const scale = percentage ? 100 / (event.currentTarget.parentElement?.parentElement?.clientWidth || 100) : 1; update(drag.current.value + (event.clientX - drag.current.x) * scale * (reverse ? -1 : 1)) } }}
    onPointerUp={event => { drag.current = null; event.currentTarget.releasePointerCapture(event.pointerId) }} onLostPointerCapture={() => { drag.current = null }}
    onKeyDown={event => { if (event.key === 'ArrowLeft' || event.key === 'ArrowRight') { event.preventDefault(); update(value + (event.key === 'ArrowRight' ? 20 : -20) * (reverse ? -1 : 1)) } }} />
}
