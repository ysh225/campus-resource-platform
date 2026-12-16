<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { ApiError, campusTimestamp, explain, post, request } from '../api'
import { statusLabels, stepLabels, stepNote, type RepairCommand, type RepairCommandStatus, type RepairTicket } from './repair'
import RecordHeader from './RecordHeader.vue'

type Action = 'assign' | 'start' | 'complete' | 'accept' | 'return' | 'rate'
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
const recheckingOperation = ref<RepairCommand['operation'] | null>(null)
const error = ref('')
const ticketPath = computed(() => '/repairs/' + encodeURIComponent(props.ticket.id))
const responsePhase = computed(() => ['REPORTED', 'ASSIGNED'].includes(props.ticket.status))
const decisionLabels: Record<Action, string> = {
  assign: '确认派单', start: '确认开工', complete: '提交完工', accept: '确认验收', return: '确认退回', rate: '提交评价',
}
const dispatchCheck = computed(() => action.value === 'accept' && !!props.ticket.dispatchAcceptance)
const needsNote = computed(() => action.value === 'complete' || action.value === 'return' || dispatchCheck.value)
const needsRating = computed(() => action.value === 'rate' || (action.value === 'accept' && !dispatchCheck.value))
const deadlineLabel = computed(() => props.ticket.status === 'AWAITING_ACCEPTANCE'
  ? '验收截止' : responsePhase.value ? '响应截止' : '维修截止')
const completion = computed(() => props.ticket.status === 'AWAITING_ACCEPTANCE'
  ? [...props.ticket.steps].reverse().find(step => step.action === 'COMPLETED')?.note : null)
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
  if (needsRating.value) return !!rating.value
  if (needsNote.value) return !!note.value.trim()
  return !!action.value
})
const activeEscalation = computed(() => {
  if (props.ticket.acceptanceOverdue) return '验收已超时'
  if (props.ticket.status !== 'IN_PROGRESS' && !responsePhase.value) return null
  for (const step of [...props.ticket.steps].reverse()) {
    if (step.action.endsWith('_ESCALATED')) return stepLabels[step.action]
    if (['RETURNED', 'DISPATCH_RETURNED', 'STARTED', 'REPORTED'].includes(step.action)) return null
  }
  return null
})
const command = computed(() => props.ticket.command ?? null)
const notification = computed(() => props.ticket.notificationCommand ?? null)
const activeCommand = computed(() =>
  command.value && ['START', 'ACCEPT'].includes(command.value.operation)
    && command.value.status !== 'SUCCEEDED'
    ? command.value
    : null
)
const activeNotification = computed(() =>
  notification.value && notification.value.status !== 'SUCCEEDED'
    ? notification.value
    : null
)
const commandAction = computed(() => command.value?.operation === 'ACCEPT' ? '验收' : '开工')
const commandLabels: Record<RepairCommandStatus, string> = {
  PENDING: '正在同步',
  RETRYABLE: '暂时故障',
  UNCERTAIN: '结果未确认',
  SUCCEEDED: '操作已确认',
  REJECTED: '操作被拒绝',
  NEEDS_REVIEW: '需要重新核验',
}
const commandNotice = computed(() => {
  if (!activeCommand.value) return ''
  switch (activeCommand.value.status) {
    case 'PENDING':
      return `正在同步${commandAction.value}结果。`
    case 'RETRYABLE':
      return `${commandAction.value}服务暂时不可用，系统将自动重试。`
    case 'UNCERTAIN':
      return `${commandAction.value}结果尚未确认，系统正在安全核验；业务操作仍保持限制。`
    case 'NEEDS_REVIEW':
      return `${commandAction.value}自动重试已暂停，需要重新核验真实业务结果。`
    case 'REJECTED':
      return `${commandAction.value}已被明确拒绝，本次操作未成功。`
    default:
      return ''
  }
})
const notificationNotice = computed(() => {
  if (!activeNotification.value) return ''
  switch (activeNotification.value.status) {
    case 'PENDING':
      return '通知正在同步，不影响维修流程。'
    case 'RETRYABLE':
      return '通知服务暂时不可用，系统将自动重试，不影响维修流程。'
    case 'UNCERTAIN':
      return '通知结果尚未确认，系统正在安全核验，不影响维修流程。'
    case 'NEEDS_REVIEW':
      return '通知自动重试已暂停，需要由调度人员重新核验。'
    case 'REJECTED':
      return '通知已被明确拒绝，不影响维修流程。'
    default:
      return ''
  }
})
const displayStatus = computed(() => {
  if (activeCommand.value) return commandLabels[activeCommand.value.status]
  if (props.ticket.pendingAction === 'START') return '正在同步开工'
  if (props.ticket.pendingAction === 'ACCEPT') return '正在同步验收'
  return statusLabels[props.ticket.status]
})
const displayTone = computed(() => {
  if (activeCommand.value?.status === 'NEEDS_REVIEW') return 'warning'
  if (activeCommand.value?.status === 'REJECTED') return 'danger'
  if (activeCommand.value) return 'pending'
  if (props.ticket.pendingAction) return 'pending'
  return stateTones[props.ticket.status]
})
const canRecheck = computed(() =>
  !!command.value?.canRetry
  && command.value.needsReview
  && ['START', 'ACCEPT'].includes(command.value.operation)
)
const canRecheckNotification = computed(() =>
  !!notification.value?.canRetry
  && notification.value.needsReview
  && notification.value.operation === 'NOTIFY'
)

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
    : needsRating.value ? { rating: rating.value, note: note.value.trim() }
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

async function recheck(current: RepairCommand) {
  if (!current.canRetry || !current.needsReview || recheckingOperation.value) return
  recheckingOperation.value = current.operation
  error.value = ''
  try {
    await post<RepairCommand>(
      ticketPath.value + '/commands/' + current.operation + '/review',
      {},
    )
    emit('reload', '已发起重新核验；在服务端确认真实业务状态前，本工单仍保持限制。')
  } catch (failure) {
    const reason = explain(failure)
    if (failure instanceof ApiError && [403, 404, 409, 503].includes(failure.status)) {
      emit('reload', reason)
    } else {
      error.value = reason
    }
  } finally {
    recheckingOperation.value = null
  }
}

function recheckCore() {
  if (activeCommand.value) void recheck(activeCommand.value)
}

function recheckNotification() {
  if (notification.value) void recheck(notification.value)
}
</script>

<template>
  <article class="ticket">
    <RecordHeader :room-name="ticket.roomName" :location="ticket"
      :status="displayStatus" :tone="displayTone" />
    <p class="description">{{ ticket.description }}</p>
    <dl class="facts">
      <div class="ticket-reference"><dt>BX 单号</dt><dd>{{ referenceLabel }}</dd></div>
      <div><dt>报修人</dt><dd>{{ ticket.reporter }}</dd></div>
      <div><dt>报修时间</dt><dd>{{ campusTimestamp(ticket.reportedAt) }}</dd></div>
      <div v-if="ticket.technician"><dt>维修人员</dt><dd>{{ ticket.technician }}</dd></div>
      <div v-if="ticket.deadline"><dt>{{ deadlineLabel }}</dt><dd>{{ campusTimestamp(ticket.deadline) }}</dd></div>
      <div v-if="ticket.rating"><dt>验收评分</dt><dd>{{ ticket.rating }} / 5</dd></div>
    </dl>
    <p v-if="completion" class="description">完工说明 · {{ completion }}</p>
    <p v-if="ticket.evaluation" class="description">验收评价 · {{ ticket.evaluation }}</p>
    <p v-if="activeEscalation" class="overdue">{{ activeEscalation }}</p>
    <section v-if="commandNotice" class="command-state" :data-status="activeCommand?.status">
      <p role="status">{{ commandNotice }}</p>
      <p v-if="activeCommand?.retryable && activeCommand.nextRetryAt" class="data-note">
        下次核验时间：{{ campusTimestamp(activeCommand.nextRetryAt) }}
      </p>
      <button v-if="canRecheck" type="button" class="record-action"
        :disabled="recheckingOperation !== null" @click="recheckCore">
        {{ recheckingOperation === activeCommand?.operation ? '正在核验…' : '重新核验操作' }}
      </button>
    </section>
    <section v-if="notificationNotice" class="command-state notification-state"
      :data-status="activeNotification?.status">
      <p role="status">{{ notificationNotice }}</p>
      <p v-if="activeNotification?.retryable && activeNotification.nextRetryAt" class="data-note">
        下次核验时间：{{ campusTimestamp(activeNotification.nextRetryAt) }}
      </p>
      <button v-if="canRecheckNotification" type="button" class="record-action"
        :disabled="recheckingOperation !== null" @click="recheckNotification">
        {{ recheckingOperation === 'NOTIFY' ? '正在核验…' : '重新核验通知' }}
      </button>
    </section>
    <p v-if="syncNotice" role="alert" class="alert">{{ syncNotice }}</p>
    <details class="record-details">
      <summary>处理记录</summary>
      <dl v-if="ticket.reference" class="record-references"><div><dt>维修单号</dt><dd>{{ ticket.reference }}</dd></div></dl>
      <ol class="timeline">
        <li v-for="(step, i) in ticket.steps" :key="i">
          <strong>{{ stepLabels[step.action] || '工单进度更新' }}</strong>
          <span class="data-note">{{ step.actor === 'system' ? '系统' : step.actor }} · {{ campusTimestamp(step.at) }}</span>
          <p v-if="step.note" class="description">{{ stepNote(step.action, step.note) }}</p>
        </li>
      </ol>
    </details>
    <div v-if="!action && (ticket.canAssign || ticket.canStart || ticket.canComplete || ticket.canAccept || ticket.canRate)" class="actions">
      <button v-if="ticket.canAssign" class="record-action" @click="open('assign')">{{ ticket.technician ? '改派人员' : '指派维修人员' }}</button>
      <button v-if="ticket.canStart" class="record-action" @click="open('start')">开始维修</button>
      <button v-if="ticket.canComplete" class="record-action" @click="open('complete')">登记完工</button>
      <button v-if="ticket.canAccept" class="record-action" @click="open('accept')">{{ ticket.dispatchAcceptance ? '调度验收' : '验收通过' }}</button>
      <button v-if="ticket.canRate" class="record-action" @click="open('rate')">补充评价</button>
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
      <label v-if="needsRating">验收评分
        <select v-model="rating" required :disabled="busy">
          <option value="" disabled>选择评分</option>
          <option v-for="points in [5, 4, 3, 2, 1]" :key="points" :value="points">{{ points }} 分</option>
        </select>
      </label>
      <label v-if="needsNote || needsRating">
        {{ action === 'return' ? '返修原因' : action === 'complete' ? '完工说明' : dispatchCheck ? '验收说明' : '验收评价（选填）' }}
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
.command-state { display: grid; gap: 8px; justify-items: start; padding: 12px; border-left: 4px solid #a36a00; background: #fff8e8; }
.command-state[data-status='REJECTED'] { border-left-color: #9d2f24; background: #fff1ef; }
.notification-state { border-left-color: #5b6f82; background: #f4f7fa; }
.command-state p { margin: 0; }
</style>
