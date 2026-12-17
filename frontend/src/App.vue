<script setup lang="ts">
const sharedTest = window.location.pathname.startsWith('/test/')
import { computed, onMounted, onUnmounted, ref } from 'vue'
import { ApiError, endSession, explain, request, type User } from './api'
import LoginView from './components/LoginView.vue'
import SeatSearch from './components/SeatSearch.vue'
import BookingHistory from './components/BookingHistory.vue'
import RoomDisplay from './components/RoomDisplay.vue'

import CatalogManager from './components/CatalogManager.vue'
import OperationsView from './components/OperationsView.vue'
import AccessManager from './components/AccessManager.vue'
import AuditView from './components/AuditView.vue'
import RoomApplications from './components/RoomApplications.vue'
import RepairDesk from './components/RepairDesk.vue'

const user = ref<User | null>(null)
const canBookSeat = computed(() => user.value?.permissions.includes('SEAT_BOOK'))
const canUseRooms = computed(() => user.value?.permissions.some(
  p => p === 'ROOM_APPLY' || p === 'DEPT_APPROVE' || p === 'VENUE_APPROVE'
))
const roomMode = ref(false)
const tabs = computed(() => {
  const permissions=user.value?.permissions??[]
  return [
    {id:'reserve',label:'预约',allow:canBookSeat.value || canUseRooms.value},
    {id:'bookings',label:'我的预约',allow:canBookSeat.value || permissions.includes('ROOM_APPLY')},
    {id:'display',label:'教室签到码',allow:permissions.includes('ROOM_MANAGE')},
    {id:'catalog',label:'教室与座位',allow:permissions.includes('ROOM_MANAGE')},
    {id:'operations',label:'预约运营',allow:permissions.includes('OPERATIONS_READ') || permissions.includes('SETTINGS_MANAGE')},
    {id:'roles',label:'角色授权',allow:permissions.includes('AUTH_MANAGE')},
    {id:'audit',label:'操作审计',allow:permissions.includes('AUDIT_READ')},
    {id:'repairs',label:'物业报修',allow:true},
  ].filter(item=>item.allow)
})
const catalog = ref<InstanceType<typeof CatalogManager> | null>(null)
const tab = ref('')
const loading = ref(true)
const loadError = ref('')
const sessionMessage = ref('')
const notice = ref('')
const leaving = ref(false)
function setUser(value: User | null) {
  user.value = value
  sessionMessage.value = ''
  navigate(tabs.value[0]?.id || '')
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
  if (leaving.value || (catalog.value && !catalog.value.canLeave())) return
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
function navigate(to: string) {
  if (user.value && to !== tab.value && catalog.value && !catalog.value.canLeave()) return
  if (to === 'reserve' && tab.value !== to) roomMode.value = !canBookSeat.value
  tab.value = to
  notice.value = ''
}
onMounted(() => { window.addEventListener('session-expired', expired); void restore() })
onUnmounted(() => window.removeEventListener('session-expired', expired))
</script>
<template>
  <header class="masthead">
    <div class="mast-inner">
      <div class="brand"><img src="/campus.svg" alt="" width="38" height="38" /><span>{{ sharedTest ? '校园资源服务平台 · 测试' : '校园资源服务平台' }}</span></div>
      <div v-if="user" class="account"><span>{{ user.displayName }}</span><button class="quiet" :disabled="leaving" @click="logout">退出登录</button></div>
    </div>
  </header>
  <main v-if="loading || loadError" class="shell"><div class="panel state" role="status">{{ loading ? '正在连接…' : loadError }}<button v-if="loadError" class="quiet" @click="restore">重试</button></div></main>
  <LoginView v-else-if="!user" :session-message="sessionMessage" @signed-in="setUser" />
  <main v-else class="shell">
    <nav v-if="tabs.length" class="tabs" aria-label="工作台导航">
      <button v-for="item in tabs" :key="item.id" :aria-current="tab === item.id ? 'page' : undefined" @click="navigate(item.id)">{{item.label}}</button>
    </nav>
    <p v-if="notice" class="feedback" role="status">{{ notice }}</p>
    <RoomDisplay v-if="tab==='display'" />
    <template v-else-if="tab==='reserve'">
      <div class="page-title reservation-title">
        <template v-if="canBookSeat && canUseRooms">
          <h1>预约</h1>
          <div class="reservation-modes" role="group" aria-label="预约类型">
            <button :aria-pressed="!roomMode" @click="roomMode = false">座位预约</button>
            <button :aria-pressed="roomMode" @click="roomMode = true">教室预约</button>
          </div>
        </template>
        <h1 v-else>{{ roomMode ? '教室预约' : '座位预约' }}</h1>
      </div>
      <KeepAlive include="RoomApplications">
        <RoomApplications v-if="roomMode" :user="user" />
        <SeatSearch v-else @booked="booked" />
      </KeepAlive>
    </template>
    <BookingHistory v-else-if="tab==='bookings'" :user="user" />
    <CatalogManager ref="catalog" v-else-if="tab==='catalog'" />
    <OperationsView v-else-if="tab==='operations'" :stats="user.permissions.includes('OPERATIONS_READ')" :settings="user.permissions.includes('SETTINGS_MANAGE')" />
    <AccessManager v-else-if="tab==='roles'" />
    <AuditView v-else-if="tab==='audit'" />
    <RepairDesk v-else-if="tab==='repairs'" :user="user" />
  </main>
</template>
