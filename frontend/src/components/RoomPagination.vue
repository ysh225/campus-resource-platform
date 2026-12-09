<script setup lang="ts">
defineProps<{ page: number; count: number; disabled?: boolean }>()
defineEmits<{ 'update:page': [page: number] }>()
</script>
<template>
  <nav v-if="count > 1" class="room-pages" aria-label="教室分页">
    <button type="button" class="quiet" :disabled="disabled || page <= 1" @click="$emit('update:page', page - 1)">上一页</button>
    <span aria-live="polite">第 {{ page }} / {{ count }} 页</span>
    <button type="button" class="quiet" :disabled="disabled || page >= count" @click="$emit('update:page', page + 1)">下一页</button>
  </nav>
</template>
