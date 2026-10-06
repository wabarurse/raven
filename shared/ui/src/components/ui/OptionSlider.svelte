<script lang="ts">
  // A labelled range inside an options popover, value shown at the right.
  let { label, value, min, max, step, onchange, format = (v: number) => String(v) }: {
    label: string
    value: number
    min: number
    max: number
    step: number
    onchange: (next: number) => void
    format?: (value: number) => string
  } = $props()
</script>

<label class="knowledge-option-slider">
  <span>{label}</span><output>{format(value)}</output>
  <input type="range" aria-label={label} {min} {max} {step} {value} oninput={(e) => onchange(Number(e.currentTarget.value))} />
</label>
