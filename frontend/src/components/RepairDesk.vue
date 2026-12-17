<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import { ApiError, explain, post, request, type User } from '../api'
import { statusLabels, type RepairStatus, type RepairTicket } from './repair'
import RepairCard from './RepairCard.vue'
import RoomPicker from './RoomPicker.vue'
import type { RoomOption } from '../rooms'

const props = defineProps<{ user: User }>()
const tickets = ref<RepairTicket[]>([])
const rooms = ref<RoomOption[]>([])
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
const polling = ref(false)
const pollExhausted = ref(false)
const syncNotices = ref<Record<string, string>>({})
const statusFilter = ref<RepairStatus | 'overdue' | ''>('')
const scope = ref<'all' | 'mine' | 'todo'>('all')
type PendingAction = NonNullable<RepairTicket['pendingAction']>
const POLL_DELAYS = [3_000, 5_000, 10_000, 20_000, 30_000]
const MAX_POLL_WINDOW_MS = 5 * 60_000
const pendingExpectations = new Map<string, { action: PendingAction; ticket: RepairTicket }>()
let pollTimer: ReturnType<typeof setTimeout> | undefined
let pollWindowTimer: ReturnType<typeof setTimeout> | undefined
let pollAttempt = 0
let pollWindowStartedAt: number | undefined
let pollBudgetRemaining = MAX_POLL_WINDOW_MS
let inFlight: Promise<void> | null = null
let disposed = false
let authBlocked = false
const hasWorkQueue = computed(() =>
  props.user.permissions.some(p => p === 'REPAIR_DISPATCH' || p === 'REPAIR_WORK')
)
const visible = computed(() => tickets.value.filter(ticket => {
  if (statusFilter.value === 'overdue') {
    if (!ticket.acceptanceOverdue) return false
  } else if (statusFilter.value && statusFilter.value !== ticket.status) return false
  if (scope.value === 'mine') return ticket.reporter === props.user.username
  if (scope.value === 'todo') return ticket.canAssign || ticket.canStart || ticket.canComplete || ticket.canAccept
    || ticket.canRate || ticket.command?.canRetry || ticket.notificationCommand?.canRetry
  return true
}))

let listVersion = 0

function hasPendingWork() {
  return tickets.value.some(ticket => {
    const coreStillPolling = ticket.pendingAction != null
      && ticket.command?.status !== 'NEEDS_REVIEW'
      && ticket.command?.status !== 'REJECTED'
    return coreStillPolling || ticket.notificationCommand?.retryable === true
  })
}

function clearPollTimer() {
  if (pollTimer !== undefined) {
    clearTimeout(pollTimer)
    pollTimer = undefined
  }
}

function clearWindowTimer() {
  if (pollWindowTimer !== undefined) {
    clearTimeout(pollWindowTimer)
    pollWindowTimer = undefined
  }
}

function stopPolling(resetWindow = false) {
  clearPollTimer()
  clearWindowTimer()
  polling.value = false
  if (resetWindow) {
    pollWindowStartedAt = undefined
    pollBudgetRemaining = MAX_POLL_WINDOW_MS
    pollAttempt = 0
    pollExhausted.value = false
  }
}

function pausePollWindow() {
  if (pollWindowStartedAt !== undefined) {
    pollBudgetRemaining = Math.max(0, pollBudgetRemaining - (Date.now() - pollWindowStartedAt))
    pollWindowStartedAt = undefined
  }
  clearPollTimer()
  clearWindowTimer()
}

function exhaustPolling() {
  stopPolling()
  pollExhausted.value = true
}

function startPollWindow() {
  if (pollExhausted.value || pollWindowTimer !== undefined || !hasPendingWork()) return
  pollBudgetRemaining = Math.max(0, pollBudgetRemaining)
  if (pollBudgetRemaining === 0) {
    exhaustPolling()
    return
  }
  pollWindowStartedAt = Date.now()
  pollWindowTimer = setTimeout(exhaustPolling, pollBudgetRemaining)
}

function schedulePoll() {
  if (disposed || authBlocked || pollExhausted.value || pollTimer !== undefined || !hasPendingWork()) return
  if (document.visibilityState === 'hidden') {
    pausePollWindow()
    return
  }
  startPollWindow()
  if (pollWindowTimer === undefined) return
  const delay = POLL_DELAYS[Math.min(pollAttempt, POLL_DELAYS.length - 1)]
  pollTimer = setTimeout(() => {
    pollTimer = undefined
    if (disposed || authBlocked || document.visibilityState === 'hidden' || pollExhausted.value) return
    pollAttempt++
    void loadTickets('', { quiet: true, manual: false })
  }, delay)
}

function stopAfterAuthorizationFailure() {
  authBlocked = true
  stopPolling()
}

function confirmsExpectedState(action: PendingAction, ticket: RepairTicket) {
  if (action === 'ACCEPT') return ticket.status === 'CLOSED'
  return ['IN_PROGRESS', 'AWAITING_ACCEPTANCE', 'CLOSED'].includes(ticket.status)
}

function applyTickets(result: RepairTicket[]) {
  const previous = new Map(tickets.value.map(ticket => [ticket.id, ticket]))
  const next = new Map<string, RepairTicket>()
  for (const ticket of result) {
    if (ticket && typeof ticket.id === 'string' && typeof ticket.status === 'string') next.set(ticket.id, ticket)
  }

  const notices = { ...syncNotices.value }
  const missing = new Set<string>()
  for (const [id, expectation] of pendingExpectations) {
    const ticket = next.get(id)
    if (!ticket) {
      notices[id] = '列表未返回该工单，暂时无法确认操作结果。'
      next.set(id, previous.get(id) ?? expectation.ticket)
      missing.add(id)
      continue
    }
    if (ticket.pendingAction) {
      delete notices[id]
      expectation.ticket = ticket
      expectation.action = ticket.pendingAction
      continue
    }
    if (confirmsExpectedState(expectation.action, ticket)) {
      pendingExpectations.delete(id)
      delete notices[id]
      continue
    }
    pendingExpectations.delete(id)
    notices[id] = '工单状态未达到预期，暂时无法确认操作结果。请刷新后检查。'
  }

  for (const ticket of next.values()) {
    if (!ticket.pendingAction) continue
    if (!missing.has(ticket.id)) delete notices[ticket.id]
    pendingExpectations.set(ticket.id, { action: ticket.pendingAction, ticket })
  }

  tickets.value = Array.from(next.values())
  syncNotices.value = notices
}

function synchronizePolling() {
  if (disposed) return
  if (authBlocked || pollExhausted.value || !hasPendingWork()) {
    stopPolling(!hasPendingWork())
    return
  }
  if (document.visibilityState === 'hidden') {
    pausePollWindow()
    return
  }
  startPollWindow()
  schedulePoll()
}

function loadTickets(reason: string, options: { quiet: boolean; manual: boolean }): Promise<void> {
  if (inFlight) {
    if (!options.quiet) {
      actionError.value = reason
      loading.value = true
    }
    return inFlight
  }
  if (options.manual) {
    authBlocked = false
    pollExhausted.value = false
    pollBudgetRemaining = MAX_POLL_WINDOW_MS
    pollAttempt = 0
    clearPollTimer()
    clearWindowTimer()
    pollWindowStartedAt = undefined
  }

  const version = ++listVersion
  if (options.quiet) {
    polling.value = true
  } else {
    actionError.value = reason
    loading.value = true
    notice.value = listError.value = ''
  }

  let operation!: Promise<void>
  operation = (async () => {
    try {
      const result = await request<RepairTicket[]>('/repairs')
      if (!disposed && version === listVersion) {
        listError.value = ''
        applyTickets(result)
      }
    } catch (error) {
      if (error instanceof ApiError && (error.status === 401 || error.status === 403)) {
        stopAfterAuthorizationFailure()
      }
      if (!disposed && version === listVersion) listError.value = explain(error)
    } finally {
      if (inFlight === operation) inFlight = null
      if (!disposed) {
        loading.value = false
        polling.value = false
        synchronizePolling()
      }
    }
  })()
  inFlight = operation
  return operation
}

function refresh(reason = '') {
  return loadTickets(reason, { quiet: false, manual: true })
}

function onVisibilityChange() {
  if (disposed) return
  if (document.visibilityState === 'hidden') {
    pausePollWindow()
    return
  }
  if (!hasPendingWork() || pollExhausted.value || authBlocked) return
  authBlocked = false
  clearPollTimer()
  startPollWindow()
  void loadTickets('', { quiet: true, manual: false })
}

function updateTicket(ticket: RepairTicket) {
  listVersion++
  const previous = tickets.value.find(row => row.id === ticket.id)
  if (ticket.pendingAction) {
    pendingExpectations.set(ticket.id, { action: ticket.pendingAction, ticket })
    const notices = { ...syncNotices.value }
    delete notices[ticket.id]
    syncNotices.value = notices
  } else if (previous?.pendingAction && confirmsExpectedState(previous.pendingAction, ticket)) {
    pendingExpectations.delete(ticket.id)
  }
  const index = tickets.value.findIndex(row => row.id === ticket.id)
  if (index >= 0) tickets.value.splice(index, 1, ticket)
  else tickets.value.unshift(ticket)
  actionError.value = listError.value = ''
  notice.value = ''
  if (!ticket.pendingAction && previous?.status === 'AWAITING_ACCEPTANCE') {
    if (ticket.status === 'CLOSED') notice.value = '验收通过，工单已关闭'
    if (ticket.status === 'IN_PROGRESS') notice.value = '已退回返修，教室仍暂停预约'
  } else if (previous?.canRate && ticket.rating) {
    notice.value = '评价已提交'
  }
  synchronizePolling()
}

async function openReport() {
  creating.value = true
  loadingRooms.value = true
  formError.value = notice.value = ''
  try {
    rooms.value = await request<RoomOption[]>('/repairs/rooms')
    if (!rooms.value.some(room => room.id === roomId.value)) roomId.value = ''
  } catch (error) {
    formError.value = explain(error)
    rooms.value = []
  } finally {
    loadingRooms.value = false
  }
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

onMounted(() => {
  document.addEventListener('visibilitychange', onVisibilityChange)
  void refresh()
})

onBeforeUnmount(() => {
  disposed = true
  listVersion++
  stopPolling()
  document.removeEventListener('visibilitychange', onVisibilityChange)
})
</script>

<template>
  <div class="page-title">
    <h1>物业报修</h1>
    <button v-if="!creating" class="primary" @click="openReport">新建报修</button>
  </div>

  <form v-if="creating" class="panel editor" @submit.prevent="submit">
    <RoomPicker v-model="roomId" :rooms="rooms" label="报修教室" unpaged :disabled="loadingRooms || saving" />
    <p v-if="loadingRooms" role="status">正在读取教室…</p>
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
          <option v-if="user.permissions.includes('REPAIR_DISPATCH')" value="overdue">验收超时</option>
          <option v-for="(label, value) in statusLabels" :key="value" :value="value">{{ label }}</option>
        </select>
      </label>
    </div>
    <p v-if="actionError" class="alert" role="alert">{{ actionError }}</p>
    <p v-if="listError" class="alert" role="alert">{{ listError }}</p>
    <p v-if="notice" class="feedback" role="status">{{ notice }}</p>
    <p v-if="loading" class="data-note" role="status">正在读取工单…</p>
    <p v-else-if="polling" class="data-note" role="status">正在检查同步结果…</p>
    <p v-if="pollExhausted" class="data-note" role="status">自动检查已暂停，请手动刷新工单检查结果。</p>
    <p v-else-if="!loading && !polling && !listError && !visible.length" class="data-note">{{ tickets.length ? '当前筛选下暂无工单' : '暂无工单' }}</p>
    <RepairCard v-for="ticket in visible" :key="ticket.id" :ticket="ticket" :sync-notice="syncNotices[ticket.id]"
      @updated="updateTicket" @reload="refresh" />
  </section>
</template>
