<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import {
  ApiError,
  campusDate,
  campusTimestamp,
  explain,
  hourLabel,
  post,
  request,
  type CampusTime,
  type User
} from '../api'
import RoomPicker from './RoomPicker.vue'
import type { RoomLocation, RoomOption } from '../rooms'
import RecordHeader from './RecordHeader.vue'
import RecordSchedule from './RecordSchedule.vue'

type State = 'DEPT_PENDING' | 'VENUE_PENDING' | 'FINALIZING' | 'APPROVED' | 'REJECTED' | 'EXPIRED'
type Step = { action: string; actor: string; at: string; reason: string | null }
type Application = RoomLocation & {
  id: string
  reference: string
  roomId: string
  roomName: string
  applicant: string
  department: string
  date: string
  startHour: number
  endHour: number
  purpose: string
  status: State
  deadline: string
  reason: string | null
  canReview: boolean
  steps: Step[]
}
const props = defineProps<{ user: User }>()
const canApply = computed(() => props.user.permissions.includes('ROOM_APPLY'))
const canReview = computed(() =>
  props.user.permissions.some((p) => p === 'DEPT_APPROVE' || p === 'VENUE_APPROVE')
)
const states: Record<State, string> = {
  DEPT_PENDING: '待院系初审',
  VENUE_PENDING: '待场地终审',
  FINALIZING: '正在确认占用',
  APPROVED: '已批准',
  REJECTED: '已驳回',
  EXPIRED: '超时已撤销'
}
const stateTones = {
  DEPT_PENDING: 'pending', VENUE_PENDING: 'pending', FINALIZING: 'pending', APPROVED: 'success', REJECTED: 'danger', EXPIRED: 'neutral'
} as const
const actions: Record<string, string> = {
  SUBMITTED: '提交申请',
  DEPT_APPROVED: '初审通过',
  APPROVED: '终审通过',
  REJECTED: '申请已驳回',
  EXPIRED: '超时撤销'
}
const rooms = ref<RoomOption[]>([]),
  rows = ref<Application[]>([])
const roomId = ref(''),
  date = ref(''),
  today = ref(campusDate()),
  start = ref(9),
  end = ref(10),
  purpose = ref('')
const queue = ref(canApply.value ? 'mine' : 'todo'),
  reasons = ref<Record<string, string>>({})
const working = ref(false),
  loading = ref(false),
  error = ref(''),
  formError = ref(''),
  notice = ref('')
const currentId = ref(''),
  reasonError = ref<Record<string, string>>({})
const visible = computed(() =>
  rows.value.filter(
    (row) =>
      queue.value === 'all' ||
      (queue.value === 'mine' ? row.applicant === props.user.username : row.canReview)
  )
)
async function list() {
  rows.value = await request<Application[]>('/room-applications')
}
async function refresh() {
  if (loading.value || working.value) return
  notice.value = ''
  error.value = ''
  loading.value = true
  try {
    await list()
  } catch (e) {
    error.value = explain(e)
  } finally {
    loading.value = false
  }
}
async function loadRooms() {
  formError.value = ''
  try {
    const [spaces, clock] = await Promise.all([
      request<RoomOption[]>('/room-applications/rooms'),
      request<CampusTime>('/rooms/time')
    ])
    rooms.value = spaces
    today.value = clock.date
    date.value = new Date(Date.parse(clock.date + 'T12:00:00Z') + 86400000).toISOString().slice(0, 10)
  } catch (e) {
    formError.value = explain(e)
  }
}
async function submit() {
  if (working.value) return
  notice.value = formError.value = ''
  if (end.value <= start.value) {
    formError.value = '结束时间须晚于开始时间。'
    return
  }
  working.value = true
  try {
    await post('/room-applications', {
      roomId: roomId.value,
      date: date.value,
      startHour: start.value,
      endHour: end.value,
      purpose: purpose.value.trim()
    })
    purpose.value = ''
    queue.value = 'mine'
    notice.value = '申请已提交，等待院系初审。'
    try {
      await list()
    } catch (e) {
      error.value = explain(e)
    }
  } catch (e) {
    formError.value = explain(e)
  } finally {
    working.value = false
  }
}
async function decide(row: Application, decision: 'APPROVE' | 'REJECT') {
  if (working.value) return
  const reason = (reasons.value[row.id] || '').trim()
  delete reasonError.value[row.id]
  if (decision === 'REJECT' && !reason) {
    reasonError.value[row.id] = '驳回前请填写原因。'
    return
  }
  working.value = true
  currentId.value = row.id
  notice.value = ''
  try {
    await post('/room-applications/' + encodeURIComponent(row.id) + '/decisions', { decision, reason })
    delete reasons.value[row.id]
    notice.value =
      decision === 'REJECT'
        ? '申请已驳回'
        : row.status === 'DEPT_PENDING'
          ? '初审已通过，等待场地终审。'
          : '终审已通过。'
    try {
      await list()
    } catch (e) {
      error.value = explain(e)
    }
  } catch (e) {
    reasonError.value[row.id] = explain(e)
    if (e instanceof ApiError && (e.status === 409 || e.status === 403 || e.status === 503)) {
      try {
        await list()
        if (!visible.value.some((r) => r.id === row.id)) error.value = explain(e)
      } catch (refreshError) {
        error.value = explain(refreshError)
      }
    }
  } finally {
    working.value = false
    currentId.value = ''
  }
}
onMounted(() => {
  if (canApply.value) void loadRooms()
  void refresh()
})
</script>
<template>
  <div class="page-title"><h1>整教室预约</h1></div>
  <form v-if="canApply" class="panel editor" @submit.prevent="submit">
    <h2>用室申请</h2>
    <RoomPicker v-model="roomId" :rooms="rooms" label="申请教室" :disabled="working" />
    <div class="form-grid">
      <label>使用日期<input v-model="date" type="date" :min="today" required /></label>
      <label
        >开始时间<select v-model.number="start">
          <option v-for="n in 24" :key="n" :value="n - 1">{{ hourLabel(n - 1) }}</option>
        </select></label
      >
      <label
        >结束时间<select v-model.number="end">
          <option v-for="n in 24" :key="n" :value="n">{{ hourLabel(n) }}</option>
        </select></label
      >
    </div>
    <label
      >用室事由<textarea
        class="field-input"
        v-model.trim="purpose"
        required
        maxlength="500"
        placeholder="请填写活动或使用目的"
      ></textarea>
    </label>
    <p v-if="formError" class="alert" role="alert">
      {{ formError }}
      <button v-if="!rooms.length" class="quiet" type="button" @click="loadRooms">重试</button>
    </p>
    <p v-else-if="!rooms.length" class="data-note">暂无可供申请的教室</p>
    <div><button class="primary" :disabled="working || !roomId">提交申请</button></div>
  </form>
  <p v-if="notice" role="status" class="feedback">{{ notice }}</p>
  <section class="panel editor">
    <div class="small-title">
      <h2>{{ canReview ? '审批工作台' : '申请记录' }}</h2>
      <button class="quiet" :disabled="working || loading" @click="refresh">刷新申请</button>
    </div>
    <label v-if="canReview"
      >查看范围<select v-model="queue">
        <option value="todo">待我审批</option>
        <option v-if="canApply" value="mine">我的申请</option>
        <option value="all">可查看的申请</option>
      </select></label
    >
    <p v-if="loading" role="status" class="data-note">正在读取申请…</p>
    <p v-if="error" role="alert" class="alert">{{ error }}</p>
    <p v-if="!visible.length && !loading && !error" class="data-note">
      {{ queue === 'todo' ? '暂无待审申请' : '暂无申请记录' }}
    </p>
    <article v-for="row in visible" :key="row.id" class="application-row">
      <RecordHeader :room-name="row.roomName" :location="row" :status="states[row.status]" :tone="stateTones[row.status]" />
      <RecordSchedule :date="row.date" :start-hour="row.startHour" :end-hour="row.endHour" />
      <p class="record-purpose">{{ row.purpose }}</p>
      <p v-if="canReview" class="data-note">申请人　{{ row.applicant }}</p>
      <p v-if="row.reason" class="record-note">{{ row.reason }}</p>
      <details class="history-trail record-details">
        <summary>审批记录</summary>
        <dl v-if="row.reference" class="record-references"><div><dt>申请单号</dt><dd>{{ row.reference }}</dd></div></dl>
        <p class="data-note" v-if="row.deadline">审批截止　{{ campusTimestamp(row.deadline) }}</p>
        <ol>
          <li v-for="(s, i) in row.steps" :key="i">
            <strong>{{ actions[s.action] || '申请进度更新' }}</strong> · {{ s.actor === 'system' ? '系统' : s.actor }} · {{ campusTimestamp(s.at)
            }}<span v-if="s.reason"> · {{ s.reason }}</span>
          </li>
        </ol>
      </details>
      <div v-if="row.canReview" class="review-actions">
        <label
          >审批意见<input v-model="reasons[row.id]" maxlength="500" placeholder="驳回时填写原因"
        /></label>
        <p v-if="reasonError[row.id]" class="alert" role="alert">{{ reasonError[row.id] }}</p>
        <div class="actions">
          <button class="primary" :disabled="working" @click="decide(row, 'APPROVE')">
            {{ currentId === row.id ? '处理中…' : '通过申请' }}</button
          ><button class="quiet danger" :disabled="working" @click="decide(row, 'REJECT')">驳回申请</button>
        </div>
      </div>
    </article>
  </section>
</template>
<style scoped>
.application-row {
  border-top: 1px solid var(--line);
  padding: 18px 0 0;
  display: grid;
  gap: 9px;
}
.application-row p {
  overflow-wrap: anywhere;
}
.history-trail {
  font-size: 0.91rem;
}
.history-trail summary {
  color: var(--green);
  cursor: pointer;
}
.history-trail p,
.history-trail li {
  margin-top: 6px;
}
.review-actions {
  display: grid;
  gap: 10px;
}
</style>
