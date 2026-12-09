<script setup lang="ts">
import { onMounted, onUnmounted, ref, watch } from 'vue'
import { explain, request, type DailyCode, type Room } from '../api'

import { roomAddress, compareRooms } from '../rooms'
import RoomPicker from './RoomPicker.vue'

const rooms = ref<Room[]>([])
const roomId = ref('')
const code = ref<DailyCode | null>(null)
const error = ref('')
const loading = ref(true)
let version = 0
let refresh: number | undefined

async function loadCode() {
  const fetchVersion = ++version
  code.value = null
  error.value = ''
  if (!roomId.value) { loading.value = false; return }
  loading.value = true
  try {
    const value = await request<DailyCode>('/rooms/' + encodeURIComponent(roomId.value) + '/check-in-code')
    if (fetchVersion === version) code.value = value
  } catch (e) { if (fetchVersion === version) error.value = explain(e) }
  finally { if (fetchVersion === version) loading.value = false }
}
async function loadRooms() {
  error.value = ''
  loading.value = true
  try {
    rooms.value = (await request<(Room & {enabled:boolean;retired:boolean})[]>('/manage/rooms')).filter(r=>r.enabled && !r.retired).sort(compareRooms)
    roomId.value = rooms.value[0]?.id || ''
    if (!roomId.value) loading.value = false
  } catch (e) { error.value = explain(e); loading.value = false }
}
watch(roomId, loadCode)
onMounted(() => { void loadRooms(); refresh = window.setInterval(() => { if (roomId.value) void loadCode() }, 60000) })
onUnmounted(() => { ++version; window.clearInterval(refresh) })
</script>
<template>
  <div class="page-title"><h1>教室签到码</h1></div>
  <section class="panel display-panel">
    <RoomPicker v-if="rooms.length" v-model="roomId" :rooms="rooms" label="教室" />
    <div v-if="error" class="state" role="alert">{{ error }} <button class="quiet" @click="roomId ? loadCode() : loadRooms()">重试</button></div>
    <div v-else-if="loading" class="state" role="status">正在读取签到码…</div>
    <div v-else-if="code" class="room-code" aria-live="polite"><h2>{{ code.roomName }}</h2><span>{{ roomAddress(code) }}</span><output aria-label="当日签到码">{{ code.code }}</output><span>{{ code.date }} 有效</span></div>
    <p v-else class="state">当前账号暂无可管理的教室。</p>
  </section>
</template>
