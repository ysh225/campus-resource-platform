<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref, watch } from 'vue'
import {
  ApiError,
  campusDate,
  explain,
  hourLabel,
  post,
  request,
  type CampusTime,
  type User
} from '../api'
import RoomPicker from './RoomPicker.vue'
import { followingOpenDate, isOpenDay, openingHours, type Application, type OpenRoom } from './application'
import ApplicationSummary from './ApplicationSummary.vue'

const props = defineProps<{ user: User }>()
const canApply = computed(() => props.user.permissions.includes('ROOM_APPLY'))
const canReview = computed(() =>
  props.user.permissions.some((p) => p === 'DEPT_APPROVE' || p === 'VENUE_APPROVE')
)
const rooms = ref<OpenRoom[]>([]),
  rows = ref<Application[]>([])
const roomId = ref(''),
  date = ref(''),
  start = ref<number | null>(9),
  end = ref<number | null>(10),
  purpose = ref('')
const loadingRooms = ref(true)
const room = computed(() => rooms.value.find(r => r.id === roomId.value))
const now = ref(0)
const today = computed(() => campusDate(new Date(now.value)))
let offset = 0
let timer: number | undefined
const starts = computed(() => room.value ? openingHours(room.value, date.value, now.value) : [])
const ends = computed(() => start.value === null || !room.value ? [] :
  Array.from({length: room.value.closeHour - start.value}, (_, i) => start.value! + i + 1))
const nextDate = computed(() => room.value ? followingOpenDate(room.value, date.value < today.value ? today.value : date.value) : '')
const weekdays = computed(() => {
  const days = room.value?.weekdays ?? []
  if (days.length === 7) return '每天'
  return [...days].sort().map(d => '周' + '一二三四五六日'[d - 1]).join('、')
})
watch(starts, hours => {
  if (start.value === null || !hours.includes(start.value)) start.value = hours[0] ?? null
})
watch(ends, hours => {
  if (end.value === null || !hours.includes(end.value)) end.value = hours[0] ?? null
})
onUnmounted(() => window.clearInterval(timer))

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
  loadingRooms.value = true
  formError.value = ''
  try {
    const [spaces, clock] = await Promise.all([
      request<OpenRoom[]>('/room-applications/rooms'),
      request<CampusTime>('/rooms/time')
    ])
    rooms.value = spaces
    now.value = Date.parse(clock.now)
    offset = now.value - Date.now()
    window.clearInterval(timer)
    if (!clock.fixed) timer = window.setInterval(() => { now.value = Date.now() + offset }, 1000)
    date.value = spaces.length ? followingOpenDate(spaces[0], clock.date) : ''
  } catch (e) {
    formError.value = explain(e)
  } finally {
    loadingRooms.value = false
  }
}
async function submit() {
  if (working.value) return
  notice.value = formError.value = ''
  if (start.value === null || end.value === null || !starts.value.includes(start.value) || !ends.value.includes(end.value)) {
    formError.value = '请选择开放时间内的有效时段。'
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
  <form v-if="canApply" class="panel editor" aria-label="用室申请" @submit.prevent="submit">
    <p v-if="loadingRooms" class="data-note" role="status">正在读取开放时间…</p>
    <RoomPicker v-else-if="rooms.length" v-model="roomId" :rooms="rooms" label="申请教室" :disabled="working" inline />
    <p v-if="room" class="data-note">开放时间　{{ weekdays }}　{{ hourLabel(room.openHour) }}–{{ hourLabel(room.closeHour) }}</p>
    <div class="form-grid">
      <label>使用日期<input v-model="date" type="date" :min="today" required /></label>
      <label>开始时间
        <select v-model="start" :disabled="!starts.length" required>
          <option v-if="!starts.length" :value="null">暂无时段</option>
          <option v-for="hour in starts" :key="hour" :value="hour">{{ hourLabel(hour) }}</option>
        </select>
      </label>
      <label>结束时间
        <select v-model="end" :disabled="!ends.length" required>
          <option v-if="!ends.length" :value="null">暂无时段</option>
          <option v-for="hour in ends" :key="hour" :value="hour">{{ hourLabel(hour) }}</option>
        </select>
      </label>
    </div>
    <p v-if="room && date && !starts.length" role="status" class="data-note">
      {{ !isOpenDay(room, date) ? '所选日期教室未开放。' : '所选日期已无可申请时段。' }}
      <button v-if="nextDate" type="button" class="quiet" @click="date = nextDate">改选 {{ nextDate }}</button>
    </p>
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
    <p v-else-if="!loadingRooms && !rooms.length" class="data-note">暂无可供申请的教室</p>
    <div><button class="primary" :disabled="working || !roomId || !ends.length">提交申请</button></div>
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
      <ApplicationSummary :row="row" :can-review="canReview" />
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
.review-actions {
  display: grid;
  gap: 10px;
}
</style>
