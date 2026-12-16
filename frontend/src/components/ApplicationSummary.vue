<script setup lang="ts">
import { campusTimestamp } from '../api'
import type { Application } from './application'
import RecordHeader from './RecordHeader.vue'
import RecordSchedule from './RecordSchedule.vue'

defineProps<{ row: Application; canReview?: boolean; history?: boolean }>()
type State = Application['status']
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
</script>
<template>
  <RecordHeader :heading="history ? 'h2' : 'h3'" :room-name="row.roomName" :location="row" :status="states[row.status]" :tone="stateTones[row.status]" />
  <RecordSchedule :date="row.date" :start-hour="row.startHour" :end-hour="row.endHour" />
  <p class="record-purpose"><span v-if="history">教室预约 · </span>{{ row.purpose }}</p>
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
</template>
<style scoped>
.record-purpose, .record-note, li { overflow-wrap: anywhere; }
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
</style>
