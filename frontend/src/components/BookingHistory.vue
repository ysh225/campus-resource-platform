<script setup lang="ts">
import { computed, onMounted, ref, watch } from 'vue'
import { explain, hourLabel, post, request, type Booking, type User, type CampusTime } from '../api'
import { deadlineLabel, useSeatClock } from './seatClock'
import RecordHeader from './RecordHeader.vue'
import RecordSchedule from './RecordSchedule.vue'

import type { Application } from './application'
import ApplicationSummary from './ApplicationSummary.vue'

const props = defineProps<{ user: User }>()
const hasSeats = props.user.permissions.includes('SEAT_BOOK')
const hasRooms = props.user.permissions.includes('ROOM_APPLY')
const applications = ref<Application[]>([])
const bookings = ref<Booking[]>([])
const { clock, now, today, hour, sync } = useSeatClock()
const loading = ref(true)
const error = ref('')
const codes = ref<Record<string,string>>({})
const feedback = ref<Record<string, { message: string; failed: boolean }>>({})
const saving = ref('')
const filter = ref<'all'|'seats'|'rooms'|'missed'>('all')
const items = computed(() => {
  if (filter.value === 'missed') return bookings.value.filter(b => b.status === 'MISSED')
  if (filter.value === 'seats') return bookings.value
  if (filter.value === 'rooms') return applications.value
  return [...bookings.value, ...applications.value].sort((a,b) =>
    b.date.localeCompare(a.date) || b.startHour - a.startHour)
})
const reusing = ref<Booking | null>(null)
const reuseDate = ref('')
const reuseHour = ref(9)
const reuseHours = ref(1)
const minimum = computed(() => reuseDate.value === today.value ? hour.value : 0)
watch(reuseDate, () => {
  reuseHour.value = Math.max(reuseHour.value, minimum.value)
  reuseHours.value = Math.min(reuseHours.value, 24 - reuseHour.value)
})
const reuseError = ref('')
const message = ref('')
function choose(b: Booking) {
  if (reusing.value?.id === b.id) {
    reusing.value = null
    return
  }
  reusing.value = b
  reuseError.value = ''
  const day = today.value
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
  const [seats, rooms] = await Promise.allSettled([
    hasSeats ? Promise.all([request<Booking[]>('/reservations'), request<CampusTime>('/rooms/time')]) : null,
    hasRooms ? request<Application[]>('/room-applications?mine=true') : []
  ])
  if (seats.status === 'fulfilled' && seats.value) {
    const [records, time] = seats.value
    bookings.value = records
    sync(time)
  } else if (seats.status === 'rejected') {
    bookings.value = []
    error.value = '座位预约读取失败。' + explain(seats.reason)
  }
  if (rooms.status === 'fulfilled') {
    applications.value = rooms.value.filter(row => row.applicant === props.user.username)
  } else {
    applications.value = []
    error.value += '教室预约读取失败。' + explain(rooms.reason)
  }
  loading.value = false
}
function checkWindow(booking: Booking) {
  const start = Date.parse(booking.date + 'T' + hourLabel(booking.startHour) + ':00+08:00')
  if (now.value < start) return '未到签到时间'
  return now.value < Date.parse(booking.checkInDeadline) ? '可签到' : '签到已截止'
}
function bookingStatus(booking: Booking) {
  switch (booking.status) {
    case 'CANCELLED_REPAIR': return '因维修取消'
    case 'MISSED': return '未签到违约'
    case 'CHECKED_IN': return '已签到'
    default: return checkWindow(booking)
  }
}
function bookingTone(booking: Booking) {
  if (booking.status === 'CANCELLED_REPAIR') return 'warning'
  if (booking.status === 'MISSED') return 'danger'
  if (booking.status === 'CHECKED_IN') return 'success'
  return checkWindow(booking) === '可签到' ? 'active' : 'neutral'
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
onMounted(load)
</script>
<template>
  <div class="page-title"><h1>我的预约</h1><button class="quiet" :disabled="loading || !!saving" @click="load">刷新</button></div>
  <div v-if="hasSeats" class="toolbar">
    <label>记录类型<select v-model="filter" @change="reusing = null"><option value="all">全部预约</option><option v-if="hasRooms" value="seats">座位预约</option><option v-if="hasRooms" value="rooms">教室预约</option><option value="missed">违约记录</option></select></label>
  </div>
  <p v-if="message" class="feedback" role="status">{{ message }}</p>
  <p v-if="error" class="alert" role="alert">{{ error }} <button class="quiet" @click="load">重试</button></p>
  <section class="record-list" aria-label="预约记录">
    <p v-if="loading" class="state" role="status">正在读取预约…</p>
    <p v-else-if="!items.length && !error" class="state">{{ filter==='missed' ? '暂无违约记录' : '暂无预约记录' }}</p>
    <article v-for="b in items" v-else :key="('seatId' in b ? 'seat-' : 'room-') + b.id" class="record-card">
      <ApplicationSummary v-if="'applicant' in b" :row="b" history />
      <template v-else>
        <RecordHeader :room-name="b.roomName" :location="b" :seat-label="b.seatLabel"
          :status="bookingStatus(b)" :tone="bookingTone(b)" heading="h2" />
        <RecordSchedule :date="b.date" :start-hour="b.startHour" :end-hour="b.endHour" />
        <p v-if="b.status === 'CANCELLED_REPAIR'" class="record-note" data-tone="warning">
          {{ b.cancelReason || '场地维修' }}，本次免记违约。
        </p>
        <template v-if="b.status === 'RESERVED' && checkWindow(b) === '可签到'">
          <p class="muted">请在 {{ deadlineLabel(b.checkInDeadline) }} 前签到</p>
          <form class="inline-form" @submit.prevent="checkIn(b)">
            <label>教室签到码<input v-model="codes[b.id]" required autocomplete="off" autocapitalize="characters" spellcheck="false" maxlength="8" placeholder="输入教室屏幕上的编码" /></label>
            <button class="primary" :disabled="!!saving || !codes[b.id]?.trim()">签到</button>
          </form>
        </template>
        <p v-if="b.status === 'RESERVED' && checkWindow(b) === '未到签到时间'" class="muted">开始后 15 分钟内可签到</p>
        <div class="record-footer">
          <details v-if="b.reference || b.repairReference" class="record-details">
            <summary>预约详情</summary>
            <dl class="record-references">
              <div v-if="b.reference"><dt>预约单号</dt><dd>{{ b.reference }}</dd></div>
              <div v-if="b.repairReference"><dt>关联维修单</dt><dd>{{ b.repairReference }}</dd></div>
            </dl>
          </details>
          <button class="record-action" :disabled="!!saving" :aria-expanded="reusing?.id === b.id" @click="choose(b)">
            {{ reusing?.id === b.id ? '收起预约表单' : '再次预约该座位' }}
          </button>
        </div>
        <form v-if="reusing?.id === b.id" class="record-form" @submit.prevent="rebook">
          <div class="form-grid"><label>新预约日期<input type="date" v-model="reuseDate" :min="today" required></label>
          <label>新开始整点<input type="number" :min="minimum" max="23" v-model.number="reuseHour" required></label>
          <label>预约小时数<input type="number" min="1" :max="Math.min(clock?.maxHours || 4, 24 - reuseHour)" v-model.number="reuseHours" required></label></div>
          <p v-if="reuseDate === today && reuseHour === hour" class="muted">下单后 15 分钟内签到，最晚至预约结束。</p>
          <p v-if="reuseError" role="alert" class="alert">{{ reuseError }}</p>
          <div class="actions"><button class="primary" :disabled="!!saving">确认新预约</button></div>
        </form>
        <p v-if="feedback[b.id]" :role="feedback[b.id].failed ? 'alert' : 'status'" :class="feedback[b.id].failed ? 'alert' : 'feedback'">{{ feedback[b.id].message }}</p>
      </template>
    </article>
  </section>
</template>
