<script setup lang="ts">
import { onMounted, onUnmounted, ref } from 'vue'
import { ApiError, endSession, explain, request, type User } from './api'
import LoginView from './components/LoginView.vue'
import SeatSearch from './components/SeatSearch.vue'
import BookingHistory from './components/BookingHistory.vue'
import RoomDisplay from './components/RoomDisplay.vue'

const user = ref<User | null>(null)
const tab = ref<'seats' | 'bookings'>('seats')
const loading = ref(true)
const loadError = ref('')
const sessionMessage = ref('')
const notice = ref('')
const leaving = ref(false)
function setUser(value: User | null) {
  user.value = value
  notice.value = ''
  sessionMessage.value = ''
  tab.value = 'seats'
}
async function restore() {
  loading.value = true
  loadError.value = ''
  try {
    setUser(await request<User>('/me'))
  } catch (e) {
    if (!(e instanceof ApiError && e.status === 401)) loadError.value = explain(e)
  } finally { loading.value = false }
}
async function logout() {
  if (leaving.value) return
  leaving.value = true
  try { await endSession(); setUser(null) } catch (e) { notice.value = explain(e) }
  finally { leaving.value = false }
}
function expired() {
  setUser(null)
  sessionMessage.value = '登录已过期，请重新登录。'
}
function booked() {
  tab.value = 'bookings'
  notice.value = '预约成功'
}
function navigate(to: 'seats' | 'bookings') {
  tab.value = to
  notice.value = ''
}
onMounted(() => { window.addEventListener('session-expired', expired); void restore() })
onUnmounted(() => window.removeEventListener('session-expired', expired))
</script>
<template>
  <header class="masthead">
    <div class="mast-inner">
      <div class="brand"><img src="/campus.svg" alt="" width="38" height="38" /><span>校园资源服务平台</span></div>
      <div v-if="user" class="account"><span>{{ user.displayName }}</span><button class="quiet" :disabled="leaving" @click="logout">退出登录</button></div>
    </div>
  </header>
  <main v-if="loading || loadError" class="shell"><div class="panel state" role="status">{{ loading ? '正在连接…' : loadError }}<button v-if="loadError" class="quiet" @click="restore">重试</button></div></main>
  <LoginView v-else-if="!user" :session-message="sessionMessage" @signed-in="setUser" />
  <main v-else class="shell">
    <nav v-if="user.role === 'STUDENT'" class="tabs" aria-label="座位服务">
      <button :aria-current="tab === 'seats' ? 'page' : undefined" @click="navigate('seats')">座位预约</button>
      <button :aria-current="tab === 'bookings' ? 'page' : undefined" @click="navigate('bookings')">我的预约</button>
    </nav>
    <p v-if="notice" class="feedback" role="status">{{ notice }}</p>
    <RoomDisplay v-if="user.role === 'ROOM_ADMIN'" />
    <SeatSearch v-else-if="tab === 'seats'" @booked="booked" />
    <BookingHistory v-else />
  </main>
</template>
