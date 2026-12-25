<script lang="ts">
  let { label, start = 0, kind = "plain", tags = [], onchange }: { label: string; start?: number; kind?: "plain" | "loud"; tags?: string[]; onchange?: (n: number) => void } = $props();
  let n = $state(start);
</script>

<div class="counter {kind}">
  <span>{label}</span>
  <button onclick={() => { n++; onchange?.(n); }}>Count {n}</button>
  {#each tags as tag}<i>{tag}</i>{/each}
</div>

<style>
  .counter button { padding: 8px 16px; }
  .loud { font-weight: 700; }
</style>
