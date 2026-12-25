<script>
  // A story inside its decorators, which are components with children. The first layer is the outermost.
  import Layers from "./Layers.svelte";
  let { layers } = $props();
  const [layer, ...inner] = layers;
</script>

{#if inner.length}
  <layer.Component {...layer.props}><Layers layers={inner} /></layer.Component>
{:else}
  <layer.Component {...layer.props} />
{/if}
