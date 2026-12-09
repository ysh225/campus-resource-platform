<script setup lang="ts">
import { computed } from 'vue'
import { hourLabel } from '../api'

const props = defineProps<{ date: string; startHour: number; endHour: number }>()
const dateFormat = new Intl.DateTimeFormat('zh-CN', {
  timeZone: 'Asia/Shanghai', year: 'numeric', month: 'long', day: 'numeric', weekday: 'short'
})
const day = computed(() => dateFormat.format(new Date(props.date + 'T12:00:00+08:00')))
</script>

<template>
  <p class="record-schedule">
    <time :datetime="date">{{ day }}</time>
    <strong>{{ hourLabel(startHour) }}–{{ hourLabel(endHour) }}</strong>
  </p>
</template>
