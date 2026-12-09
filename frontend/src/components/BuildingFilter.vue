<script setup lang="ts">
import { computed } from 'vue'
import { buildingNames, type RoomLocation } from '../rooms'

const props = defineProps<{ rooms: readonly RoomLocation[]; disabled?: boolean }>()
const building = defineModel<string | null>({ required: true })
const names = computed(() => buildingNames(props.rooms))
</script>
<template>
  <label>教学楼
    <select v-model="building" :disabled="disabled">
      <option value="">全部教学楼</option>
      <option v-for="name in names" :key="name" :value="name">{{ name }}</option>
      <option v-if="rooms.some(room => !room.building)" :value="null">地址待补录</option>
    </select>
  </label>
</template>
