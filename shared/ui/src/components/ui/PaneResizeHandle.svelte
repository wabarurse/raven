<script lang="ts">
  // A vertical splitter: drag with the pointer, or focus it and use ←/→.
  let {
    label,
    value,
    onchange,
    min = 220,
    max = 480,
    reverse = false,
    percentage = false,
    class: className = '',
  }: { label: string; value: number; onchange: (value: number) => void; min?: number; max?: number; reverse?: boolean; percentage?: boolean; class?: string } = $props()

  let drag: { x: number; value: number } | null = null
  const update = (next: number) => onchange(Math.round(Math.max(min, Math.min(max, next))))
</script>

<!-- A focusable separator is an interactive widget (ARIA window splitter). -->
<!-- svelte-ignore a11y_no_noninteractive_tabindex, a11y_no_noninteractive_element_interactions -->
<div
  role="separator"
  aria-label={label}
  aria-orientation="vertical"
  aria-valuenow={value}
  aria-valuemin={min}
  aria-valuemax={max}
  tabindex="0"
  class="knowledge-resizer {className}"
  onpointerdown={(event) => { event.preventDefault(); drag = { x: event.clientX, value }; event.currentTarget.setPointerCapture(event.pointerId) }}
  onpointermove={(event) => {
    if (!drag) return
    const scale = percentage ? 100 / (event.currentTarget.parentElement?.parentElement?.clientWidth || 100) : 1
    update(drag.value + (event.clientX - drag.x) * scale * (reverse ? -1 : 1))
  }}
  onpointerup={(event) => { drag = null; event.currentTarget.releasePointerCapture(event.pointerId) }}
  onlostpointercapture={() => (drag = null)}
  onkeydown={(event) => { if (event.key === 'ArrowLeft' || event.key === 'ArrowRight') { event.preventDefault(); update(value + (event.key === 'ArrowRight' ? 20 : -20) * (reverse ? -1 : 1)) } }}
></div>
