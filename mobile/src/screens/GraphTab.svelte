<script lang="ts">
  // Graph tab: the shared graph screen (filters, groups, display, forces,
  // saved views, local graph focus). "Back to note" returns to the Notes tab;
  // opening a node pushes its screen.
  import GraphScreen from '@ui/features/graph/GraphScreen.svelte'
</script>

<div class="mobile-screen mobile-safe-top mobile-graph">
  <GraphScreen />
</div>
