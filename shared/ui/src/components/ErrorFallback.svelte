<script lang="ts">
  let { error, reset }: { error: unknown; reset: () => void } = $props()
  const message = $derived(error && typeof error === 'object' && 'message' in error ? String(error.message) : 'An unexpected error occurred')
</script>

<div class="knowledge-empty">
  <p role="alert">{message}</p>
  <button type="button" onclick={reset}>Try again</button>
</div>
