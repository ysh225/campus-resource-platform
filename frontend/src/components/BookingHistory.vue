<script setup lang="ts">
import { onMounted, onUnmounted, ref } from 'vue'
import { explain, hourLabel, post, request, type Booking, type CampusTime } from '../api'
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
  <section class="panel history">
    <p v-if="loading" class="state" role="status">正在读取预约…</p>
    <p v-else-if="error" class="state" role="alert">{{ error }} <button class="quiet" @click="load">重试</button></p>
    <p v-else-if="!bookings.length" class="state">暂无预约记录</p>
    <article v-for="b in bookings" v-else :key="b.id" class="booking">
      <div class="booking-top"><h2>{{ b.roomName }} · {{ b.seatLabel }}</h2><span class="badge" :class="{ done: b.status === 'CHECKED_IN' }">{{ b.status === 'CHECKED_IN' ? '已签到' : checkWindow(b) }}</span></div>
      <p class="booking-time">{{ b.date }}　{{ hourLabel(b.startHour) }}–{{ hourLabel(b.endHour) }}</p>
      <form v-if="b.status === 'RESERVED' && checkWindow(b) === '可签到'" class="inline-form" @submit.prevent="checkIn(b)">
        <label>教室签到码<input v-model="codes[b.id]" required autocomplete="off" autocapitalize="characters" spellcheck="false" maxlength="8" placeholder="输入教室屏幕上的编码" /></label>
        <button class="primary" :disabled="!!saving || !codes[b.id]?.trim()">签到</button>
      </form>
      <p v-if="b.status === 'RESERVED' && checkWindow(b) === '未到签到时间'" class="muted">开始后 15 分钟内可签到</p>
      <p v-if="feedback[b.id]" :role="feedback[b.id].failed ? 'alert' : 'status'" :class="feedback[b.id].failed ? 'alert' : 'feedback'">{{ feedback[b.id].message }}</p>
    </article>
  </section>
</template>
