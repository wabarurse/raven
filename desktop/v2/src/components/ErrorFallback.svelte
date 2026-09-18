<script lang="ts">
  let { error, reset }: { error: unknown; reset: () => void } = $props()
  const message = $derived(error && typeof error === 'object' && 'message' in error ? String(error.message) : 'An unexpected error occurred')
</script>

<div class="flex h-full flex-col items-center justify-center gap-3 p-8 text-center">
  <p class="text-sm text-red-400">{message}</p>
  <button type="button" onclick={reset} class="rounded-md bg-neutral-800 px-3 py-1.5 text-xs text-neutral-300 transition-colors hover:bg-neutral-700">Try again</button>
</div>
