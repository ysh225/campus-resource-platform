<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref } from 'vue'
import { explain, hourLabel, post, request, type Booking, type CampusTime } from '../api'
import { roomAddress } from '../rooms'

const bookings = ref<Booking[]>([])
const clock = ref<CampusTime | null>(null)
const now = ref(0)
let readAt = 0
let timer: number | undefined
const loading = ref(true)
const error = ref('')
const codes = ref<Record<string,string>>({})
const feedback = ref<Record<string, { message: string; failed: boolean }>>({})
const saving = ref('')
const filter = ref<'all'|'missed'>('all')
const items = computed(() => bookings.value.filter(b => filter.value === 'all' || b.status === 'MISSED'))
const reusing = ref<Booking | null>(null)
const reuseDate = ref('')
const reuseHour = ref(9)
const reuseHours = ref(1)
const reuseError = ref('')
const message = ref('')
function choose(b: Booking) {
  reusing.value = b
  reuseError.value = ''
  const day = clock.value?.date || b.date
  reuseDate.value = new Date(Date.parse(day+'T12:00:00Z') + 86400000).toISOString().slice(0,10)
  reuseHour.value = b.startHour
  reuseHours.value = Math.min(clock.value?.maxHours || 4, b.endHour - b.startHour)
}
async function rebook() {
  const b = reusing.value
  if (!b || saving.value) return
  saving.value = b.id
  reuseError.value = ''
  try {
    await post('/reservations', {seatId:b.seatId, date:reuseDate.value, startHour:reuseHour.value, endHour:reuseHour.value + reuseHours.value})
    reusing.value = null
    filter.value = 'all'
    message.value = '新预约已保存'
    await load()
  } catch(e) { reuseError.value = explain(e) }
  finally { saving.value = '' }
}
async function load() {
  loading.value = true
  error.value = ''
  try {
    const [items, time] = await Promise.all([request<Booking[]>('/reservations'),request<CampusTime>('/rooms/time')])
    bookings.value = items
    clock.value = time
    readAt = performance.now()
    updateClock()
  } catch (e) { error.value = explain(e) }
  finally { loading.value = false }
}
function updateClock() {
  if (clock.value) now.value = Date.parse(clock.value.now) + (clock.value.fixed ? 0 : performance.now() - readAt)
}
function checkWindow(booking: Booking) {
  const difference = now.value - Date.parse(booking.date + 'T' + hourLabel(booking.startHour) + ':00+08:00')
  if (difference < 0) return '未到签到时间'
  return difference < 15 * 60000 ? '可签到' : '签到已截止'
}
function bookingStatus(booking: Booking) {
  switch (booking.status) {
    case 'CANCELLED_REPAIR': return '因维修取消'
    case 'MISSED': return '未签到违约'
    case 'CHECKED_IN': return '已签到'
    default: return checkWindow(booking)
  }
}
async function checkIn(booking: Booking) {
  if (saving.value) return
  saving.value = booking.id
  delete feedback.value[booking.id]
  try {
    const updated = await post<Booking>('/reservations/' + encodeURIComponent(booking.id) + '/check-in', {code: (codes.value[booking.id] || '').trim().toUpperCase()})
    bookings.value = bookings.value.map(item => item.id === updated.id ? updated : item)
    delete codes.value[booking.id]
    feedback.value[booking.id] = { message: '签到成功', failed: false }
  } catch (e) { feedback.value[booking.id] = { message: explain(e), failed: true } }
  finally { saving.value = '' }
}
onMounted(() => { void load(); timer = window.setInterval(updateClock,1000) })
onUnmounted(() => window.clearInterval(timer))
</script>
<template>
  <div class="page-title"><h1>我的预约</h1><button class="quiet" :disabled="loading || !!saving" @click="load">刷新</button></div>
  <div class="toolbar">
    <label>记录类型<select v-model="filter"><option value="all">全部预约</option><option value="missed">违约记录</option></select></label>
  </div>
  <p v-if="message" class="feedback" role="status">{{ message }}</p>
  <form v-if="reusing" class="panel editor" @submit.prevent="rebook">
    <h2>再次预约 · {{ reusing.roomName }} {{ reusing.seatLabel }}</h2>
    <p class="room-address">{{ roomAddress(reusing) }}</p>
    <div class="form-grid"><label>新预约日期<input type="date" v-model="reuseDate" :min="clock?.date" required></label>
    <label>新开始整点<input type="number" min="0" max="23" v-model.number="reuseHour" required></label>
    <label>预约小时数<input type="number" min="1" :max="Math.min(clock?.maxHours || 4, 24 - reuseHour)" v-model.number="reuseHours" required></label></div>
    <p v-if="reuseError" role="alert" class="alert">{{ reuseError }}</p>
    <div class="actions"><button class="primary" :disabled="!!saving">确认新预约</button><button class="quiet" type="button" :disabled="!!saving" @click="reusing=null">取消</button></div>
  </form>
  <section class="panel history">
    <p v-if="loading" class="state" role="status">正在读取预约…</p>
    <p v-else-if="error" class="state" role="alert">{{ error }} <button class="quiet" @click="load">重试</button></p>
    <p v-else-if="!items.length" class="state">{{ filter==='missed' ? '暂无违约记录' : '暂无预约记录' }}</p>
    <article v-for="b in items" v-else :key="b.id" class="booking">
      <div class="booking-top"><h2>{{ b.roomName }} · {{ b.seatLabel }}</h2><span class="badge" :class="{ done: b.status === 'CHECKED_IN' }">{{ bookingStatus(b) }}</span></div>
      <p class="room-address">{{ roomAddress(b) }}</p>
      <p class="booking-time">{{ b.date }}　{{ hourLabel(b.startHour) }}–{{ hourLabel(b.endHour) }}</p>
      <div v-if="b.status === 'CANCELLED_REPAIR'" class="data-note">
        <p>{{ b.cancelReason || '场地维修' }}，本次免记违约。</p>
        <p v-if="b.repairTicket">维修工单 {{ b.repairTicket }}</p>
      </div>
      <form v-if="b.status === 'RESERVED' && checkWindow(b) === '可签到'" class="inline-form" @submit.prevent="checkIn(b)">
        <label>教室签到码<input v-model="codes[b.id]" required autocomplete="off" autocapitalize="characters" spellcheck="false" maxlength="8" placeholder="输入教室屏幕上的编码" /></label>
        <button class="primary" :disabled="!!saving || !codes[b.id]?.trim()">签到</button>
      </form>
      <p v-if="b.status === 'RESERVED' && checkWindow(b) === '未到签到时间'" class="muted">开始后 15 分钟内可签到</p>
      <button class="quiet" :disabled="!!saving" @click="choose(b)">再次预约该座位</button>
      <p v-if="feedback[b.id]" :role="feedback[b.id].failed ? 'alert' : 'status'" :class="feedback[b.id].failed ? 'alert' : 'feedback'">{{ feedback[b.id].message }}</p>
    </article>
  </section>
</template>
