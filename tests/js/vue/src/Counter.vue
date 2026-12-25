<script setup lang="ts">
import { ref } from "vue";
const props = withDefaults(defineProps<{ label: string; start?: number; kind?: "plain" | "loud"; tags?: string[] }>(), { start: 0, kind: "plain", tags: () => [] });
const emit = defineEmits<{ change: [n: number] }>();
const n = ref(props.start);
</script>

<template>
  <div class="counter" :class="kind">
    <span>{{ label }}</span>
    <button @click="n++; emit('change', n)">Count {{ n }}</button>
    <i v-for="tag in tags" :key="tag">{{ tag }}</i>
  </div>
</template>

<style scoped>
.counter button { padding: 8px 16px; }
.loud { font-weight: 700; }
</style>
