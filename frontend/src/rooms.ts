import { computed, ref, watch, type ComputedRef } from 'vue'

export type RoomLocation = {
  building: string | null
  floor: number | null
  roomNumber: string | null
}

export type RoomOption = RoomLocation & { id: string; name: string }
export const ROOMS_PER_PAGE = 3
const nameOrder = new Intl.Collator('zh-CN', { numeric: true })

export function roomAddress(room: RoomLocation) {
  const floor = room.floor == null ? '' : room.floor < 0 ? `地下${-room.floor}层` : `${room.floor}楼`
  return [room.building, floor, room.roomNumber].filter(Boolean).join(' ') || '地址待补录'
}

export function compareRooms(a: RoomOption, b: RoomOption) {
  if (Boolean(a.building) !== Boolean(b.building)) return a.building ? -1 : 1
  return nameOrder.compare(a.building ?? '', b.building ?? '')
    || (a.floor ?? 0) - (b.floor ?? 0)
    || nameOrder.compare(a.roomNumber ?? '', b.roomNumber ?? '')
    || nameOrder.compare(a.name, b.name)
    || a.id.localeCompare(b.id)
}

export function buildingNames(rooms: readonly RoomLocation[]) {
  return Array.from(new Set(rooms.map(room => room.building).filter((name): name is string => Boolean(name))))
    .sort(nameOrder.compare)
}

export function useRoomPages<T>(rooms: ComputedRef<T[]>) {
  const page = ref(1)
  const count = computed(() => Math.max(1, Math.ceil(rooms.value.length / ROOMS_PER_PAGE)))
  const visible = computed(() => rooms.value.slice((page.value - 1) * ROOMS_PER_PAGE, page.value * ROOMS_PER_PAGE))
  watch(count, max => { if (page.value > max) page.value = max })
  return { page, count, visible }
}
