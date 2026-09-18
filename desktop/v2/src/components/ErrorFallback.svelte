<script lang="ts">
  let { error, reset }: { error: unknown; reset: () => void } = $props()
  const message = $derived(error && typeof error === 'object' && 'message' in error ? String(error.message) : 'An unexpected error occurred')
</script>

<div class="error-fallback">
  <p class="notice error" role="alert">{message}</p>
  <button type="button" onclick={reset}>try again</button>
</div>
