<script setup lang="ts">
import { computed, onMounted, ref, watch } from 'vue'
import { ApiError, explain, hourLabel, outlets, post, request, type Booking, type CampusTime, type Outlet, type Room, type Seat } from '../api'

import { compareRooms, roomAddress, useRoomPages } from '../rooms'
import { useSeatClock } from './seatClock'
import BuildingFilter from './BuildingFilter.vue'
import RoomPagination from './RoomPagination.vue'

const emit = defineEmits<{ booked: [] }>()
const rooms = ref<Room[]>([])
const { clock: campus, today, hour: currentHour, sync } = useSeatClock()
const date = ref('')
const start = ref(8)
const duration = ref(1)
const building = ref<string | null>('')
const outlet = ref<Outlet | ''>('')
const seats = ref<Seat[]>([])
const selected = ref<Seat | null>(null)
const setupError = ref('')
const searchError = ref('')
const bookingError = ref('')
const loading = ref(false)
const saving = ref(false)
let revision = 0
const end = computed(() => start.value + duration.value)
const minimum = computed(() => date.value === today.value ? currentHour.value : 0)
const hours = computed(() => Array.from({length: 24 - minimum.value}, (_, i) => minimum.value + i))
watch([today, minimum], () => {
  if (!campus.value || !date.value) return
  if (date.value < today.value) date.value = today.value
  if (start.value < minimum.value) start.value = minimum.value
})
const groups = computed(() => {
  const byRoom = new Map<string, Seat[]>()
  for (const seat of seats.value) {
    const group = byRoom.get(seat.roomId)
    if (group) group.push(seat)
    else byRoom.set(seat.roomId, [seat])
  }
  return rooms.value
    .filter(room => byRoom.has(room.id) && (building.value === '' || room.building === building.value))
    .sort(compareRooms)
    .map(room => ({ room, seats: byRoom.get(room.id)! }))
})
const seatCount = computed(() => groups.value.reduce((sum, group) => sum + group.seats.length, 0))
const { page, count, visible } = useRoomPages(groups)

function choosePage(next: number) {
  page.value = next
  selected.value = null
  bookingError.value = ''
}
const nextDay = (day: string) => new Date(Date.parse(day + 'T12:00:00Z') + 86400000).toISOString().slice(0,10)

async function prepare() {
  setupError.value = ''
  try {
    const [clock, spaces] = await Promise.all([request<CampusTime>('/rooms/time'), request<Room[]>('/rooms')])
    const earliest = Math.max(8, clock.hour)
    date.value = earliest < 22 ? clock.date : nextDay(clock.date)
    start.value = earliest < 22 ? earliest : 8
    rooms.value = spaces
    sync(clock)
  } catch (e) { setupError.value = explain(e) }
}

async function findSeats() {
  const active = ++revision
  selected.value = null
  page.value = 1
  seats.value = []
  searchError.value = ''
  loading.value = false
  if (!campus.value || !date.value) return
  if (end.value > 24) { searchError.value = '请选择同一天内的时段。'; return }
  loading.value = true
  const q = new URLSearchParams({ date: date.value, startHour: String(start.value), endHour: String(end.value) })
  if (building.value) q.set('building', building.value)
  if (outlet.value) q.set('outlet', outlet.value)
  try {
    const result = await request<Seat[]>('/seats?' + q)
    if (active === revision) seats.value = result
  } catch (e) {
    if (active === revision) searchError.value = explain(e)
  } finally { if (active === revision) loading.value = false }
}
watch([campus, date, start, duration, building, outlet], () => { bookingError.value = ''; void findSeats() })

async function reserve() {
  if (!selected.value || saving.value) return
  saving.value = true
  bookingError.value = ''
  try {
    await post<Booking>('/reservations', { seatId: selected.value.id, date: date.value, startHour: start.value, endHour: end.value })
    emit('booked')
  } catch (e) {
    bookingError.value = e instanceof ApiError ? explain(e) : '连接中断，请在“我的预约”中核对预约结果。'
    if (e instanceof ApiError && e.status === 409) await findSeats()
  } finally { saving.value = false }
}
onMounted(prepare)
</script>
<template>
  <div v-if="setupError" class="panel state" role="alert">{{ setupError }} <button class="quiet" @click="prepare">重试</button></div>
  <p v-else-if="!campus" role="status" class="state panel">正在读取教室…</p>
  <div v-else class="workspace">
    <aside class="panel filter-panel">
      <h2>筛选条件</h2>
      <p v-if="campus.fixed" class="clock">演示时间　{{ campus.date }} {{ hourLabel(campus.hour).slice(0,3) }}{{ String(campus.minute).padStart(2, '0') }}</p>
      <fieldset class="filters" :disabled="saving">
        <label>日期<input v-model="date" type="date" :min="today" required /></label>
        <div class="pair">
          <label>开始时间<select v-model.number="start"><option v-for="hour in hours" :key="hour" :value="hour">{{ hourLabel(hour) }}</option></select></label>
          <label>时长<select v-model.number="duration"><option v-for="h in campus.maxHours" :key="h" :value="h">{{ h }} 小时</option></select></label>
        </div>
        <p v-if="date === today && start === currentHour" class="muted">下单后 15 分钟内签到，最晚至预约结束。</p>
        <BuildingFilter v-model="building" :rooms="rooms" />
        <label>插座<select v-model="outlet"><option value="">全部类型</option><option v-for="(text,k) in outlets" :key="k" :value="k">{{ text }}</option></select></label>
      </fieldset>
    </aside>
    <section class="panel results">
      <div class="section-head"><h2>可预约座位</h2><span v-if="!loading && !searchError && date">{{ groups.length }} 间教室 · {{ seatCount }} 个座位</span></div>
      <p v-if="loading" role="status" class="state">正在查找座位…</p>
      <p v-else-if="searchError" role="alert" class="state">{{ searchError }} <button class="quiet" @click="findSeats">重试</button></p>
      <p v-else-if="!date" class="state">请选择预约日期。</p>
      <p v-else-if="!seatCount" class="state">当前条件下没有可预约座位，可更换时段或教学楼。</p>
      <div v-for="g in visible" :key="g.room.id" class="room-group">
        <div class="seat-room-heading">
          <div><h3>{{ g.room.name }}</h3><p v-if="g.room.building" class="room-address">{{ roomAddress(g.room) }}</p></div>
          <span>{{ g.seats.length }} 个可选座位</span>
        </div>
        <div class="seat-grid">
          <button v-for="s in g.seats" :key="s.id" class="seat" :disabled="saving" :aria-pressed="selected?.id === s.id"
            :aria-label="g.room.name + ' ' + s.label + ' ' + outlets[s.outlet]" @click="selected = s; bookingError = ''">
            <strong>{{ s.label }}</strong><span>{{ outlets[s.outlet] }}</span>
          </button>
        </div>
      </div>
      <RoomPagination :page="page" :count="count" :disabled="saving" @update:page="choosePage" />
      <p v-if="bookingError" class="alert" role="alert">{{ bookingError }}</p>
      <div v-if="seatCount" class="action-row">
        <div v-if="selected" class="summary"><strong>{{ selected.roomName }} · 座位 {{ selected.label }}</strong><span v-if="selected.building">{{ roomAddress(selected) }}</span><span>{{ date }}　{{ hourLabel(start) }}–{{ hourLabel(end) }}</span></div>
        <span v-else class="muted">请选择座位</span>
        <button class="primary" :disabled="!selected || saving" @click="reserve">{{ saving ? '预约中…' : '确认预约' }}</button>
      </div>
    </section>
  </div>
</template>
