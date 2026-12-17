<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { compareRooms, roomAddress, ROOMS_PER_PAGE, useRoomPages, type RoomOption } from '../rooms'
import BuildingFilter from './BuildingFilter.vue'
import RoomPagination from './RoomPagination.vue'

const props = defineProps<{
  rooms: readonly RoomOption[]
  label: string
  disabled?: boolean
  inline?: boolean
  unpaged?: boolean
}>()
const selected = defineModel<string>({ required: true })
const building = ref<string | null>('')
const listed = computed(() => props.rooms.filter(room => building.value === '' || room.building === building.value).sort(compareRooms))
const { page, count, visible: pageRooms } = useRoomPages(listed)
const visible = computed(() => props.unpaged ? listed.value : pageRooms.value)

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
    if (!props.unpaged) {
      page.value = 1 + Math.floor(listed.value.findIndex(option => option.id === room.id) / ROOMS_PER_PAGE)
    }
  } else {
    if (!listed.value.length) building.value = ''
    choosePage(1)
  }
}, { immediate: true })
</script>
<template>
  <div class="room-picker" :class="{ 'inline-picker': inline }">
    <BuildingFilter class="building-field" :model-value="building" :rooms="rooms" :disabled="disabled" @update:model-value="filterBuilding" />
    <label v-if="!inline">{{ label }}
      <select v-model="selected" :disabled="disabled || !visible.length" required>
        <option v-if="!visible.length" value="">暂无教室</option>
        <option v-for="room in visible" :key="room.id" :value="room.id">{{ room.name }} · {{ roomAddress(room) }}</option>
      </select>
    </label>
    <fieldset v-if="inline && visible.length" class="room-options" :disabled="disabled">
      <legend>{{ label }}</legend>
      <div class="room-cards">
        <label v-for="room in visible" :key="room.id" class="room-card" :class="{ selected: selected === room.id }">
          <input v-model="selected" type="radio" name="roomId" :value="room.id" required />
          <span>
            <strong>{{ room.name }}</strong>
            <span class="room-address">{{ roomAddress(room) }}</span>
          </span>
        </label>
      </div>
    </fieldset>
    <RoomPagination v-if="!unpaged" :page="page" :count="count" :disabled="disabled" @update:page="choosePage" />
  </div>
</template>
<style scoped>
.inline-picker { grid-template-columns: minmax(0, 1fr); gap: 16px; }
.inline-picker .building-field { display: flex; align-items: center; gap: 12px; white-space: nowrap; }
.inline-picker .building-field :deep(select) { width: 180px; }
.room-options { min-width: 0; margin: 0; padding: 0; border: 0; }
.room-options legend { padding: 0; font-size: .89rem; font-weight: 650; margin-bottom: 8px; }
.room-cards { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 14px; }
.room-card {
  grid-template-columns: auto 1fr; align-items: center; gap: 12px; padding: 14px 16px;
  border: 1px solid var(--line); border-radius: 9px; cursor: pointer; overflow-wrap: anywhere;
}
.room-card strong { font-size: 1rem; }
.room-card .room-address { display: block; font-weight: 400; }
.room-card input { width: 18px; height: 18px; min-height: 0; margin: 0; padding: 0; accent-color: var(--green); cursor: inherit; }
.room-options:enabled .room-card:hover { border-color: var(--green); }
.room-card.selected { background: #eaf4ec; border-color: var(--green); box-shadow: inset 0 0 0 1px var(--green); color: var(--green); }
.room-options:disabled .room-card { opacity: .65; cursor: default; }
@media (max-width: 740px) {
  .room-cards { grid-template-columns: minmax(0, 1fr); gap: 8px; }
  .room-card { padding: 10px 12px; }
}
@media (max-width: 550px) {
  .inline-picker .building-field :deep(select) { flex: 1; }
}
</style>
