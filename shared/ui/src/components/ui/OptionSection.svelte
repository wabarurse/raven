<script lang="ts">
  // A small-caps heading inside an options popover (`contentClass="knowledge-options"`).
  let { label }: { label: string } = $props()
</script>

<div class="knowledge-option-section" role="presentation">{label}</div>
