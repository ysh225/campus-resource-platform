<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { compareRooms, roomAddress, ROOMS_PER_PAGE, useRoomPages, type RoomOption } from '../rooms'
import BuildingFilter from './BuildingFilter.vue'
import RoomPagination from './RoomPagination.vue'

const props = defineProps<{ rooms: readonly RoomOption[]; label: string; disabled?: boolean }>()
const selected = defineModel<string>({ required: true })
const building = ref<string | null>('')
const listed = computed(() => props.rooms.filter(room => building.value === '' || room.building === building.value).sort(compareRooms))
const { page, count, visible } = useRoomPages(listed)

function choosePage(next: number) {
  page.value = next
  selected.value = visible.value[0]?.id ?? ''
}

function filterBuilding(value: string | null) {
  building.value = value
  choosePage(1)
}

// Keep a stored selection visible when the parent opens a form or refreshes the catalogue.
watch([() => props.rooms, selected], () => {
  const room = props.rooms.find(option => option.id === selected.value)
  if (room) {
    if (building.value !== '' && room.building !== building.value) building.value = room.building
    page.value = 1 + Math.floor(listed.value.findIndex(option => option.id === room.id) / ROOMS_PER_PAGE)
  } else {
    if (!listed.value.length) building.value = ''
    choosePage(1)
  }
}, { immediate: true })
</script>
<template>
  <div class="room-picker">
    <BuildingFilter :model-value="building" :rooms="rooms" :disabled="disabled" @update:model-value="filterBuilding" />
    <label>{{ label }}
      <select v-model="selected" :disabled="disabled || !visible.length" required>
        <option v-if="!visible.length" value="">暂无教室</option>
        <option v-for="room in visible" :key="room.id" :value="room.id">{{ room.name }} · {{ roomAddress(room) }}</option>
      </select>
    </label>
    <RoomPagination :page="page" :count="count" :disabled="disabled" @update:page="choosePage" />
  </div>
</template>
