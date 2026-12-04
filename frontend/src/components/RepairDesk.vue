<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { explain, post, request, type User } from '../api'
import { statusLabels, type RepairStatus, type RepairTicket } from './repair'
import RepairCard from './RepairCard.vue'

const props = defineProps<{ user: User }>()
const tickets = ref<RepairTicket[]>([])
const rooms = ref<{ id: string; name: string }[]>([])
const creating = ref(false)
const saving = ref(false)
const loading = ref(false)
const loadingRooms = ref(false)
const roomId = ref('')
const description = ref('')
const formError = ref('')
const listError = ref('')
const actionError = ref('')
const notice = ref('')
const statusFilter = ref<RepairStatus | ''>('')
const scope = ref<'all' | 'mine' | 'todo'>('all')
const hasWorkQueue = computed(() =>
  props.user.permissions.some(p => p === 'REPAIR_DISPATCH' || p === 'REPAIR_WORK')
)
const visible = computed(() => tickets.value.filter(ticket => {
  if (statusFilter.value && statusFilter.value !== ticket.status) return false
  if (scope.value === 'mine') return ticket.reporter === props.user.username
  if (scope.value === 'todo') return ticket.canAssign || ticket.canStart || ticket.canComplete || ticket.canAccept
  return true
}))

// Ignore a list response started before a more recent refresh or ticket update.
let listVersion = 0
async function refresh(reason = '') {
  actionError.value = reason
  const version = ++listVersion
  loading.value = true
  notice.value = listError.value = ''
  try {
    const result = await request<RepairTicket[]>('/repairs')
    if (version === listVersion) tickets.value = result
  } catch (error) {
    if (version === listVersion) listError.value = explain(error)
  } finally {
    if (version === listVersion) loading.value = false
  }
}

async function openReport() {
  creating.value = true
  loadingRooms.value = true
  formError.value = notice.value = ''
  try {
    rooms.value = await request<{ id: string; name: string }[]>('/repairs/rooms')
    if (!rooms.value.some(room => room.id === roomId.value)) roomId.value = rooms.value[0]?.id || ''
  } catch (error) {
    formError.value = explain(error)
    rooms.value = []
  } finally {
    loadingRooms.value = false
  }
}

function updateTicket(ticket: RepairTicket) {
  listVersion++
  loading.value = false
  const index = tickets.value.findIndex(row => row.id === ticket.id)
  if (index >= 0) tickets.value.splice(index, 1, ticket)
  else tickets.value.unshift(ticket)
  actionError.value = listError.value = ''
}

async function submit() {
  if (saving.value || !roomId.value || !description.value.trim()) return
  formError.value = ''
  saving.value = true
  try {
    const ticket = await post<RepairTicket>('/repairs', { roomId: roomId.value, description: description.value.trim() })
    updateTicket(ticket)
    creating.value = false
    description.value = ''
    statusFilter.value = ''
    scope.value = hasWorkQueue.value ? 'mine' : 'all'
    notice.value = '报修已提交'
  } catch (error) {
    formError.value = explain(error)
  } finally {
    saving.value = false
  }
}

onMounted(() => refresh())
</script>

<template>
  <div class="page-title">
    <h1>物业报修</h1>
    <button v-if="!creating" class="primary" @click="openReport">新建报修</button>
  </div>

  <form v-if="creating" class="panel editor" @submit.prevent="submit">
    <label>报修教室
      <select v-model="roomId" required :disabled="loadingRooms || saving">
        <option v-if="!rooms.length" value="">{{ loadingRooms ? '正在读取教室…' : '暂无可报修教室' }}</option>
        <option v-for="room in rooms" :key="room.id" :value="room.id">{{ room.name }}</option>
      </select>
    </label>
    <label>故障描述
      <textarea v-model="description" class="field-input" required maxlength="500" rows="3" :disabled="saving"></textarea>
    </label>
    <p v-if="formError" class="alert" role="alert">
      {{ formError }} <button v-if="!rooms.length" type="button" class="quiet" @click="openReport">重试</button>
    </p>
    <div class="actions">
      <button class="primary" :disabled="saving || loadingRooms || !roomId || !description.trim()">提交报修</button>
      <button type="button" class="quiet" :disabled="saving || loadingRooms" @click="creating = false">收起</button>
    </div>
  </form>

  <section class="panel editor">
    <div class="small-title">
      <h2>{{ hasWorkQueue ? '工单列表' : '我的报修' }}</h2>
      <button class="quiet" :disabled="loading || saving" @click="refresh()">刷新工单</button>
    </div>
    <div class="actions">
      <label v-if="hasWorkQueue">工单范围
        <select v-model="scope">
          <option value="all">全部可见</option><option value="todo">待我处理</option><option value="mine">我报修的</option>
        </select>
      </label>
      <label>工单状态
        <select v-model="statusFilter">
          <option value="">全部状态</option>
          <option v-for="(label, value) in statusLabels" :key="value" :value="value">{{ label }}</option>
        </select>
      </label>
    </div>
    <p v-if="actionError" class="alert" role="alert">{{ actionError }}</p>
    <p v-if="listError" class="alert" role="alert">{{ listError }}</p>
    <p v-if="notice" class="feedback" role="status">{{ notice }}</p>
    <p v-if="loading" class="data-note" role="status">正在读取工单…</p>
    <p v-else-if="!listError && !visible.length" class="data-note">{{ tickets.length ? '当前筛选下暂无工单' : '暂无工单' }}</p>
    <RepairCard v-for="ticket in visible" :key="ticket.id" :ticket="ticket" @updated="updateTicket" @reload="refresh" />
  </section>
</template>
