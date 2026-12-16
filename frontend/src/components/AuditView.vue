<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { stepNote } from './repair'
import { campusTimestamp, explain, request } from '../api'

type Entry = {
  sequence: number; occurredAt: string; actor: string; actorName: string | null
  action: string; type: string; id: string; reference: string | null; resourceLabel: string | null; detail: string
}
const types: Record<string,string> = {
  M1:'座位预约', ROOM_APPLICATION:'整室申请', REPAIR:'维修工单', ROOM:'教室', SEAT:'座位',
  ROLE:'角色', ACCOUNT:'成员授权', SETTINGS:'系统设置',
}
const actions: Record<string,string> = {
  BOOK:'预约座位', CHECK_IN:'完成签到', NO_SHOW:'超时释放座位', CANCEL_FOR_REPAIR:'因维修取消预约',
  SUBMITTED:'提交用室申请', DEPT_APPROVED:'院系初审通过', APPROVED:'场地终审通过',
  REJECTED:'驳回申请', EXPIRED:'申请到期撤销', REPORTED:'提交报修', ASSIGNED:'指派维修人员',
  STARTED:'开始维修', COMPLETED:'维修完工', ACCEPTED:'通过验收', RETURNED:'退回返修',
  COMMAND_REVIEWED:'重新核验操作', COMMAND_RETRIED:'重新发起操作',
  DISPATCH_ACCEPTED:'调度员验收通过', DISPATCH_RETURNED:'调度员退回返修',
  ACCEPTANCE_ESCALATED:'验收超时升级', RATED:'报修人补充评价',
  RESPONSE_ESCALATED:'响应超时升级', RESOLUTION_ESCALATED:'处理超时升级',
  ROOM_BLOCKED:'暂停教室预约', ROOM_RELEASED:'解除工单封锁', SEAT_CANCELLED:'取消受影响的座位预约',
  ROLE_CREATED:'创建角色', GRANT_ADDED:'授予角色', GRANT_REVOKED:'撤销授权',
  CREATE_ROOM:'登记教室', UPDATE_ROOM:'更新教室', RETIRE_ROOM:'注销教室',
  CREATE_SEAT:'登记座位', UPDATE_SEAT:'更新座位', RETIRE_SEAT:'注销座位', UPDATE_LIMIT:'调整预约上限',
}
const rows = ref<Entry[]>([]), type = ref(''), id = ref(''), error = ref(''), busy = ref(false)
const clipboardStatus = ref('')
const noteActions = new Set(['REPORTED','ASSIGNED','STARTED','COMPLETED','ACCEPTED','RETURNED','REJECTED',
  'DISPATCH_ACCEPTED','DISPATCH_RETURNED','ACCEPTANCE_ESCALATED','RATED',
  'EXPIRED','RESPONSE_ESCALATED','RESOLUTION_ESCALATED'])
function description(row: Entry) {
  if (row.action === 'COMMAND_REVIEWED' || row.action === 'COMMAND_RETRIED') return stepNote(row.action, row.detail)
  if (noteActions.has(row.action)) return row.detail
  if (row.action === 'CANCEL_FOR_REPAIR' || row.action === 'SEAT_CANCELLED') return '因场地维修取消，免记违约'
  if (row.action === 'BOOK') {
    const slot = /\b(\d{4}-\d{2}-\d{2}) (\d{1,2})–(\d{1,2})$/.exec(row.detail)
    if (slot) return slot[1] + '　' + slot[2].padStart(2,'0') + ':00–' + slot[3].padStart(2,'0') + ':00'
  }
  if (row.action === 'UPDATE_LIMIT') return '单次最多 ' + row.detail + ' 小时'
  return ''
}
async function load() {
  if (busy.value) return
  busy.value = true; error.value = clipboardStatus.value = ''
  const query = new URLSearchParams()
  if (type.value) query.set('type',type.value)
  if (id.value.trim()) query.set('id',id.value.trim())
  try { rows.value = await request<Entry[]>('/audit?' + query) }
  catch (e) { error.value = explain(e) }
  finally { busy.value = false }
}
async function copyOriginal(row: Entry) {
  try {
    await navigator.clipboard.writeText(JSON.stringify(row, null, 2))
    clipboardStatus.value = '已复制原始审计记录'
  } catch { clipboardStatus.value = '浏览器未允许复制，请检查剪贴板权限。' }
}
onMounted(load)
</script>

<template>
  <div class="page-title"><h1>操作审计</h1></div>
  <section class="panel editor">
    <form class="actions" @submit.prevent="load">
      <label>资源类型<select v-model="type"><option value="">全部资源</option>
        <option v-for="(name,key) in types" :key="key" :value="key">{{ name }}</option></select></label>
      <label>业务单号<input v-model.trim="id" placeholder="例如 BX-000001"></label>
      <button class="primary" :disabled="busy">查询记录</button>
    </form>
    <p v-if="error" class="alert" role="alert">{{error}}</p>
    <p v-else-if="busy" class="data-note">正在查询…</p>
    <p v-else-if="!rows.length" class="data-note">暂无匹配记录</p>
    <ol v-else class="audit-feed">
      <li v-for="row in rows" :key="row.sequence">
        <div class="audit-line"><strong>{{ actions[row.action] || '业务操作' }}</strong><time>{{campusTimestamp(row.occurredAt)}}</time></div>
        <div class="audit-who">{{row.actorName || (row.actor === 'system' ? '系统' : row.actor)}} · {{types[row.type] || '业务资源'}}<template v-if="row.resourceLabel"> · {{row.resourceLabel}}</template></div>
        <p v-if="description(row)">{{description(row)}}</p>
        <div class="audit-meta"><span v-if="row.reference" class="audit-ref">{{row.reference}}</span>
          <button type="button" class="quiet" @click="copyOriginal(row)">复制原始记录</button></div>
      </li>
    </ol>
    <p v-if="clipboardStatus" class="feedback" role="status">{{clipboardStatus}}</p>
  </section>
</template>

<style scoped>
.audit-feed { list-style:none; padding:0; margin:0; }
.audit-feed li { padding:14px 0; border-top:1px solid var(--line); display:grid; gap:5px; overflow-wrap:anywhere; }
.audit-line,.audit-meta { display:flex; justify-content:space-between; align-items:baseline; flex-wrap:wrap; gap:6px 14px; }
.audit-line time,.audit-who,.audit-ref { color:var(--muted); font-size:.88rem; }
.audit-ref { font-variant-numeric:tabular-nums; }
.audit-meta .quiet { margin-left:auto; font-size:.85rem; }
</style>
