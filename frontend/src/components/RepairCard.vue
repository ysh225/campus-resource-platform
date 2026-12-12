<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { ApiError, campusTimestamp, explain, post, request } from '../api'
import { statusLabels, stepLabels, type RepairTicket } from './repair'
import RecordHeader from './RecordHeader.vue'

type Action = 'assign' | 'start' | 'complete' | 'accept' | 'return'
const stateTones = {
  REPORTED: 'pending', ASSIGNED: 'pending', IN_PROGRESS: 'active', AWAITING_ACCEPTANCE: 'pending', CLOSED: 'success'
} as const
const props = defineProps<{ ticket: RepairTicket; syncNotice?: string }>()
const emit = defineEmits<{ updated: [RepairTicket]; reload: [string] }>()
const action = ref<Action | null>(null)
const technicians = ref<string[]>([])
const technician = ref('')
const rating = ref<number | ''>('')
const note = ref('')
const busy = ref(false)
const submitting = ref(false)
const error = ref('')
const ticketPath = computed(() => '/repairs/' + encodeURIComponent(props.ticket.id))
const responsePhase = computed(() => ['REPORTED', 'ASSIGNED'].includes(props.ticket.status))
const decisionLabels: Record<Action, string> = {
  assign: '确认派单', start: '确认开工', complete: '提交完工', accept: '确认验收', return: '确认退回',
}
const needsNote = computed(() => action.value === 'complete' || action.value === 'return')
const referenceLabel = computed(() => props.ticket.reference?.trim() || '待补充')
const waitingText = computed(() => {
  if (!submitting.value) return ''
  return action.value === 'start' || action.value === 'accept'
    ? '正在等待座位服务确认…'
    : '正在提交操作，请稍候…'
})
const canSubmit = computed(() => {
  if (busy.value) return false
  if (action.value === 'assign') return !!technician.value
  if (action.value === 'accept') return !!rating.value
  if (needsNote.value) return !!note.value.trim()
  return !!action.value
})
const activeEscalation = computed(() => {
  if (props.ticket.status !== 'IN_PROGRESS' && !responsePhase.value) return null
  for (const step of [...props.ticket.steps].reverse()) {
    if (step.action.endsWith('_ESCALATED')) return stepLabels[step.action]
    if (['RETURNED', 'STARTED', 'REPORTED'].includes(step.action)) return null
  }
  return null
})

function reset() {
  action.value = null
  note.value = technician.value = error.value = ''
  rating.value = ''
}
watch([() => props.ticket.status, () => props.ticket.technician], reset)

async function open(kind: Action) {
  if (busy.value) return
  reset()
  action.value = kind
  if (kind !== 'assign') return
  technicians.value = []
  busy.value = true
  try {
    const choices = await request<string[]>(ticketPath.value + '/technicians')
    technicians.value = choices.filter(name => name !== props.ticket.technician)
    technician.value = technicians.value[0] || ''
  } catch (failure) {
    technicians.value = []
    error.value = explain(failure)
  } finally {
    busy.value = false
  }
}

async function submit() {
  const current = action.value
  if (!current || !canSubmit.value || submitting.value) return
  busy.value = true
  submitting.value = true
  error.value = ''
  const payload = current === 'assign' ? { technician: technician.value }
    : current === 'accept' ? { rating: rating.value, note: note.value.trim() }
    : needsNote.value ? { note: note.value.trim() } : {}
  try {
    const result = await post<RepairTicket>(ticketPath.value + '/' + current, payload)
    reset()
    emit('updated', result)
  } catch (failure) {
    const reason = explain(failure)
    if (failure instanceof ApiError && [403, 404, 409, 503].includes(failure.status)) {
      reset()
      emit('reload', reason)
    } else {
      error.value = reason
    }
  } finally {
    submitting.value = false
    busy.value = false
  }
}
</script>

<template>
  <article class="ticket">
    <RecordHeader :room-name="ticket.roomName" :location="ticket"
      :status="ticket.pendingAction === 'START' ? '正在同步开工' : ticket.pendingAction === 'ACCEPT' ? '正在同步验收' : statusLabels[ticket.status]" :tone="stateTones[ticket.status]" />
    <p class="description">{{ ticket.description }}</p>
    <dl class="facts">
      <div class="ticket-reference"><dt>BX 单号</dt><dd>{{ referenceLabel }}</dd></div>
      <div><dt>报修人</dt><dd>{{ ticket.reporter }}</dd></div>
      <div><dt>报修时间</dt><dd>{{ campusTimestamp(ticket.reportedAt) }}</dd></div>
      <div v-if="ticket.technician"><dt>维修人员</dt><dd>{{ ticket.technician }}</dd></div>
      <div v-if="ticket.deadline"><dt>{{ responsePhase ? '响应截止' : '维修截止' }}</dt><dd>{{ campusTimestamp(ticket.deadline) }}</dd></div>
      <div v-if="ticket.rating"><dt>验收评分</dt><dd>{{ ticket.rating }} / 5</dd></div>
    </dl>
    <p v-if="ticket.evaluation" class="description">验收评价 · {{ ticket.evaluation }}</p>
    <p v-if="activeEscalation" class="overdue">{{ activeEscalation }}</p>
    <p v-if="syncNotice" role="alert" class="alert">{{ syncNotice }}</p>
    <details class="record-details">
      <summary>处理记录</summary>
      <dl v-if="ticket.reference" class="record-references"><div><dt>维修单号</dt><dd>{{ ticket.reference }}</dd></div></dl>
      <ol class="timeline">
        <li v-for="(step, i) in ticket.steps" :key="i">
          <strong>{{ stepLabels[step.action] || '工单进度更新' }}</strong>
          <span class="data-note">{{ step.actor === 'system' ? '系统' : step.actor }} · {{ campusTimestamp(step.at) }}</span>
          <p v-if="step.note" class="description">{{ step.note }}</p>
        </li>
      </ol>
    </details>
    <div v-if="!action && (ticket.canAssign || ticket.canStart || ticket.canComplete || ticket.canAccept)" class="actions">
      <button v-if="ticket.canAssign" class="record-action" @click="open('assign')">{{ ticket.technician ? '改派人员' : '指派维修人员' }}</button>
      <button v-if="ticket.canStart" class="record-action" @click="open('start')">开始维修</button>
      <button v-if="ticket.canComplete" class="record-action" @click="open('complete')">登记完工</button>
      <button v-if="ticket.canAccept" class="record-action" @click="open('accept')">验收通过</button>
      <button v-if="ticket.canAccept" class="quiet danger" @click="open('return')">退回返修</button>
    </div>
    <form v-if="action" class="ticket-form" :aria-busy="submitting" @submit.prevent="submit">
      <label v-if="action === 'assign'">维修人员
        <select v-model="technician" required :disabled="busy">
          <option v-if="!technicians.length" value="">{{ busy ? '正在读取…' : '暂无可指派人员' }}</option>
          <option v-for="person in technicians" :key="person" :value="person">{{ person }}</option>
        </select>
      </label>
      <p v-if="action === 'start'" class="data-note">开工后将暂停本教室预约，并取消受影响的未签到预约。</p>
      <label v-if="action === 'accept'">验收评分
        <select v-model="rating" required :disabled="busy">
          <option value="" disabled>选择评分</option>
          <option v-for="points in [5, 4, 3, 2, 1]" :key="points" :value="points">{{ points }} 分</option>
        </select>
      </label>
      <label v-if="needsNote || action === 'accept'">
        {{ action === 'return' ? '返修原因' : action === 'complete' ? '完工说明' : '验收评价（选填）' }}
        <textarea v-model="note" class="field-input" rows="2" maxlength="500" :required="needsNote" :disabled="busy"></textarea>
      </label>
      <p v-if="waitingText" class="data-note" role="status">{{ waitingText }}</p>
      <p v-if="error" role="alert" class="alert">{{ error }}</p>
      <div class="actions">
        <button class="primary" :disabled="!canSubmit">{{ decisionLabels[action] }}</button>
        <button type="button" class="quiet" :disabled="busy" @click="reset">取消</button>
      </div>
    </form>
  </article>
</template>

<style scoped>
.ticket { display: grid; gap: 10px; border-top: 1px solid var(--line); padding-top: 20px; overflow-wrap: anywhere; }
.description { white-space: pre-line; line-height: 1.6; }
.facts { display: flex; flex-wrap: wrap; gap: 6px 24px; margin: 0; font-size: .88rem; }
.facts div { display: flex; gap: 7px; }
.facts dt { color: var(--muted); }
.facts dd { margin: 0; }
.ticket-reference dd { font-weight: 650; }
summary { color: var(--green); cursor: pointer; width: fit-content; }
.timeline { display: grid; gap: 10px; margin: 0; padding-left: 1.5em; }
.timeline li strong { margin-right: 10px; }
.ticket-form { padding: 14px; border-radius: 8px; background: #f4f6f1; display: grid; gap: 12px; }
.ticket-form select { max-width: 330px; }
.overdue { color: #8d3529; font-size: .88rem; font-weight: 650; }
</style>
