<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref, watch } from 'vue'
import { change, explain, outlets, post, request, type Outlet } from '../api'

import { buildingNames, compareRooms, roomAddress, ROOMS_PER_PAGE, useRoomPages, type RoomOption } from '../rooms'
import BuildingFilter from './BuildingFilter.vue'
import RoomPagination from './RoomPagination.vue'

type Space = RoomOption & { department:string|null; openHour:number; closeHour:number; weekdays:number[]; enabled:boolean; retired:boolean}
type ManagedSeat = {id:string; label:string; outlet:Outlet; enabled:boolean; retired:boolean}
const days = ['一','二','三','四','五','六','日']
const rooms = ref<Space[]>([]), seats = ref<ManagedSeat[]>([])
const selectedRoom = ref('')
const building = ref<string | null>('')
const listed = computed(() => rooms.value.filter(room => building.value === '' || room.building === building.value).sort(compareRooms))
const { page, count, visible } = useRoomPages(listed)
const selected = computed(() => rooms.value.find(room => room.id === selectedRoom.value))
const buildings = computed(() => buildingNames(rooms.value))

function changePage(next: number) {
  page.value = next
  selectedRoom.value = visible.value.find(room => !room.retired)?.id ?? ''
}
function selectPage(next: number) {
  if (next !== page.value && discardDraft()) changePage(next)
}
const filterVersion = ref(0)
function filterBuilding(value: string | null) {
  if (!discardDraft()) {
    // Restore the displayed option when the native select has already changed.
    filterVersion.value++
    return
  }
  building.value = value
  changePage(1)
}
function manageSeats(id: string) {
  if (id !== selectedRoom.value && discardDraft()) selectedRoom.value = id
}
const roomDraft = ref<Space|null>(null), seatDraft = ref<ManagedSeat|null>(null)
const newRoom = ref(false), newSeat = ref(false)
const busy = ref(false), error = ref(''), message = ref('')
const seatsLoading = ref(false), seatError = ref('')
const initialDraft = ref('')
const dirty = computed(() => {
  const draft = seatDraft.value ?? roomDraft.value
  return draft !== null && JSON.stringify(draft) !== initialDraft.value
})
function canLeave() {
  if (busy.value) return false
  return !dirty.value || window.confirm((seatDraft.value ? '座位' : '教室') + '信息尚未保存，确定放弃修改吗？')
}
function discardDraft() {
  if (!canLeave()) return false
  seatDraft.value = null
  roomDraft.value = null
  return true
}
function beforeUnload(event: BeforeUnloadEvent) {
  if (!dirty.value) return
  event.preventDefault()
  event.returnValue = true
}
defineExpose({ canLeave })

let seatVersion = 0
const roomPath = (id:string) => '/manage/rooms/' + encodeURIComponent(id)

async function fetchRooms() {
  rooms.value = await request<Space[]>('/manage/rooms')
  if (!listed.value.length) building.value = ''
  page.value = Math.min(page.value, count.value)
  if (!visible.value.some(r => r.id === selectedRoom.value && !r.retired)) changePage(page.value)
}
async function fetchSeats(id:string) {
  const version = ++seatVersion
  seats.value = []
  seatsLoading.value = !!id
  seatError.value = ''
  if (!id) return
  try {
    const list = await request<ManagedSeat[]>(roomPath(id)+'/seats')
    if (version===seatVersion) seats.value = list
  } catch(e) {
    if (version === seatVersion) seatError.value = explain(e)
  } finally {
    if (version === seatVersion) seatsLoading.value = false
  }
}
watch(selectedRoom, id => { void fetchSeats(id) }, {flush:'sync'})
function refreshRooms() {
  if (!discardDraft()) return
  void action(async () => {
    const previous = selectedRoom.value
    await fetchRooms()
    if (previous === selectedRoom.value) await fetchSeats(previous)
  })
}
async function action(work:()=>Promise<void>) {
  if (busy.value) return
  error.value = message.value = ''
  busy.value = true
  try { await work() } catch(e) { error.value=explain(e) } finally { busy.value=false }
}
function editRoom(room?: Space) {
  if (!discardDraft()) return
  newRoom.value = !room
  roomDraft.value = room ? {...room, weekdays:[...room.weekdays]} :
    {id:'', name:'', building:'', floor:null, roomNumber:'', department:null, openHour:8, closeHour:22, weekdays:[1,2,3,4,5,6,7], enabled:true, retired:false}
  initialDraft.value = JSON.stringify(roomDraft.value)
}
function saveRoom() {
  const draft=roomDraft.value
  if (!draft) return
  if (!draft.building?.trim() || !Number.isInteger(draft.floor) || draft.floor === 0 || !draft.roomNumber?.trim()) {
    error.value='请填写教学楼、楼层（非零整数）和房号。'; return
  }
  if (!draft.weekdays.length || draft.closeHour<=draft.openHour) {
    error.value='请选择开放日，并将关闭时间设在开放时间之后。'; return
  }
  void action(async()=>{
    const payload = {...draft, id: draft.id || undefined, name: draft.name.trim(),
      building: draft.building?.trim(), roomNumber: draft.roomNumber?.trim(),
      department: draft.department?.trim() || null, weekdays: [...draft.weekdays].sort()}
    let id = draft.id
    if (newRoom.value) id = (await post<Space>('/manage/rooms', payload)).id
    else await change(roomPath(id), 'PUT', payload)
    roomDraft.value=null
    await fetchRooms()
    const saved = rooms.value.find(room => room.id === id)
    if (saved) {
      if (building.value !== '' && building.value !== saved.building) building.value = saved.building
      page.value = 1 + Math.floor(listed.value.findIndex(room => room.id === id) / ROOMS_PER_PAGE)
      selectedRoom.value = id
    }
    message.value='教室已保存'
  })
}
function editSeat(seat?: ManagedSeat) {
  if (!discardDraft()) return
  newSeat.value=!seat
  seatDraft.value=seat ? {...seat} : {id:'',label:'',outlet:'NONE',enabled:true,retired:false}
  initialDraft.value = JSON.stringify(seatDraft.value)
}
function saveSeat() {
  const draft=seatDraft.value
  if (!draft || !selectedRoom.value) return
  void action(async()=>{
    const base=roomPath(selectedRoom.value)+'/seats'
    const id=draft.id.trim()
    await change(newSeat.value ? base : base+'/'+encodeURIComponent(id),newSeat.value?'POST':'PUT',
      {...draft,id:id || undefined,label:draft.label.trim()})
    seatDraft.value=null
    await fetchSeats(selectedRoom.value)
    message.value='座位已保存'
  })
}
function retire(kind:'room'|'seat',id:string,name:string) {
  if (!window.confirm('确定注销「'+name+'」？历史记录将保留。')) return
  if (!discardDraft()) return
  void action(async()=>{
    await change(kind==='room'?roomPath(id):roomPath(selectedRoom.value)+'/seats/'+encodeURIComponent(id),'DELETE')
    roomDraft.value=seatDraft.value=null
    await fetchRooms()
    await fetchSeats(selectedRoom.value)
    message.value='已注销'
  })
}
onMounted(() => {
  window.addEventListener('beforeunload', beforeUnload)
  void action(fetchRooms)
})
onUnmounted(() => window.removeEventListener('beforeunload', beforeUnload))
</script>
<template>
  <div class="page-title"><h1>教室与座位</h1><button class="primary" :disabled="busy" @click="editRoom()">登记教室</button></div>
  <p v-if="error" class="alert" role="alert">{{ error }}</p><p v-if="message" role="status" class="feedback">{{ message }}</p>
  <form v-if="roomDraft" class="panel editor catalog" @submit.prevent="saveRoom">
    <h2>{{ newRoom ? '登记教室' : '编辑教室' }}</h2>
    <div class="form-grid">
      <label>教室名称<input v-model.trim="roomDraft.name" required></label>
      <label>教学楼<input v-model.trim="roomDraft.building" required list="known-buildings" placeholder="如 教学楼A"></label>
      <datalist id="known-buildings"><option v-for="name in buildings" :key="name" :value="name" /></datalist>
      <label>楼层<input v-model.number="roomDraft.floor" required type="number" step="1" placeholder="如 2"></label>
      <label>房号<input v-model.trim="roomDraft.roomNumber" required placeholder="如 B102"></label>
      <label>所属院系<input v-model="roomDraft.department" placeholder="留空对全校开放"></label>
      <label>开放整点<input v-model.number="roomDraft.openHour" type="number" min="0" max="23" required></label>
      <label>关闭整点<input v-model.number="roomDraft.closeHour" type="number" min="1" max="24" required></label>
    </div>
    <fieldset class="choices"><legend>开放日</legend><label v-for="(day,i) in days" :key="day" class="choice"><input type="checkbox" v-model="roomDraft.weekdays" :value="i+1">周{{ day }}</label></fieldset>
    <label class="choice"><input type="checkbox" v-model="roomDraft.enabled">启用教室</label>
    <div class="actions"><button class="primary" :disabled="busy">保存教室</button><button type="button" class="quiet" @click="discardDraft" :disabled="busy">取消</button></div>
  </form>
  <section class="panel editor catalog">
    <div class="small-title"><h2>教室目录</h2><button class="quiet" :disabled="busy" @click="refreshRooms">刷新</button></div>
    <BuildingFilter :key="filterVersion" :rooms="rooms" :model-value="building" :disabled="busy" @update:model-value="filterBuilding" />
    <div v-if="visible.length" class="data-scroll"><table class="data-table"><thead><tr><th>教室</th><th>位置</th><th>院系</th><th>开放时间</th><th>状态</th><th>操作</th></tr></thead>
      <tbody><tr v-for="room in visible" :key="room.id"><td data-label="教室">{{ room.name }}</td><td data-label="位置">{{ roomAddress(room) }}</td><td data-label="院系">{{room.department || '全校'}}</td>
        <td data-label="开放时间">{{room.openHour}}:00–{{room.closeHour}}:00<br><small>周{{room.weekdays.map(i=>days[i-1]).join('、')}}</small></td>
        <td data-label="状态">{{room.retired?'已注销':room.enabled?'启用':'停用'}}</td>
        <td data-label="操作"><div class="row-tools" v-if="!room.retired"><button class="quiet" :disabled="busy" :aria-pressed="selectedRoom===room.id" @click="manageSeats(room.id)">管理座位</button><button class="quiet" :disabled="busy" @click="editRoom(room)">编辑</button><button class="quiet danger" :disabled="busy" @click="retire('room',room.id,room.name)">注销</button></div></td></tr></tbody>
    </table></div><p v-else-if="!busy && !error" class="data-note">当前范围暂无可管理的教室</p>
    <RoomPagination :page="page" :count="count" :disabled="busy" @update:page="selectPage" />
  </section>
  <section class="panel editor catalog">
    <div class="small-title"><h2>座位目录</h2><button v-if="selectedRoom" class="quiet" :disabled="busy || seatsLoading || !!seatError" @click="editSeat()">登记座位</button></div>
    <p v-if="selected" class="room-address">{{ selected.name }} · {{ roomAddress(selected) }}</p>
    <form v-if="seatDraft" class="editor" @submit.prevent="saveSeat">
      <div class="form-grid">
        <label>座位名称<input v-model.trim="seatDraft.label" required></label><label>插座类型<select v-model="seatDraft.outlet"><option v-for="(name,key) in outlets" :key="key" :value="key">{{name}}</option></select></label></div>
      <label class="choice"><input type="checkbox" v-model="seatDraft.enabled">启用座位</label>
      <div class="actions"><button class="primary" :disabled="busy">保存座位</button><button class="quiet" type="button" @click="discardDraft" :disabled="busy">取消</button></div>
    </form>
    <p v-if="seatsLoading" role="status" class="data-note">正在读取座位…</p>
    <p v-else-if="seatError" role="alert" class="alert">{{ seatError }}
      <button class="quiet" type="button" @click="fetchSeats(selectedRoom)">重试</button>
    </p>
    <div v-else-if="seats.length" class="data-scroll"><table class="data-table"><thead><tr><th>座位</th><th>插座</th><th>状态</th><th>操作</th></tr></thead>
      <tbody><tr v-for="seat in seats" :key="seat.id"><td data-label="座位">{{seat.label}}</td><td data-label="插座">{{outlets[seat.outlet]}}</td><td data-label="状态">{{seat.retired?'已注销':seat.enabled?'启用':'停用'}}</td>
        <td data-label="操作"><div v-if="!seat.retired" class="row-tools"><button class="quiet" :disabled="busy" @click="editSeat(seat)">编辑</button><button class="quiet danger" :disabled="busy" @click="retire('seat',seat.id,seat.label)">注销</button></div></td></tr></tbody></table></div>
    <p v-else-if="selectedRoom && !busy" class="data-note">暂无座位</p>
  </section>
</template>
<style scoped>
.catalog { grid-template-columns: minmax(0, 1fr); }
.row-tools [aria-pressed="true"] { background: #eaf4ec; }
@media (max-width: 800px) {
  .catalog .data-table, tbody, tr { display: grid; min-width: 0; }
  thead { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); }
  tbody { gap: 12px; }
  tr { padding: 10px 14px; border: 1px solid var(--line); border-radius: 10px; gap: 6px; }
  .catalog td {
    display: block; padding: 0 0 0 5em; border: 0; white-space: normal;
    overflow-wrap: anywhere; line-height: 1.6; min-width: 0;
  }
  td::before { content: attr(data-label); float: left; margin-left: -5em; color: var(--muted); }
  .catalog td:last-child { padding: 0; }
  td:last-child::before { display: none; }
  .row-tools { border-top: 1px solid var(--line); padding-top: 6px; gap: 4px 10px; }
  .row-tools button { min-height: 40px; }
  .catalog form.editor { padding: 0; }
}
</style>
