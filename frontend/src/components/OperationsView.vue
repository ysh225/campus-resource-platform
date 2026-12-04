<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { campusDate, campusTimestamp, change, explain, request, type CampusTime } from '../api'

const props=defineProps<{settings:boolean; stats:boolean}>()
type Stats={roomId:string;roomName:string;reservations:number;checkedIn:number;violations:number;cancelled:number}
const date=ref(campusDate()), rows=ref<Stats[]>([]), max=ref<number|null>(null)
const selectedRoom=ref('')
const visibleRows=computed(()=>selectedRoom.value ? rows.value.filter(row=>row.roomId===selectedRoom.value) : rows.value)
const error=ref(''), saveError=ref(''), notice=ref(''), loading=ref(false), busy=ref(false)
async function fetchStats() {
  loading.value=true; error.value=''
  try {
    rows.value=await request<Stats[]>('/operations/seat-stats?'+new URLSearchParams({date:date.value}))
    if (!rows.value.some(row=>row.roomId===selectedRoom.value)) selectedRoom.value=''
  }
  catch(e){ rows.value=[]; error.value=explain(e) } finally {loading.value=false}
}
const sourceNames = { M1: '个人预约', M2: '整室申请', M3: '维修工单' }
const sourceActions: Record<string, string> = {
  RESERVED: '已预约', CHECKED_IN: '已签到', MISSED: '未签到违约', CANCELLED_REPAIR: '因维修取消',
  APPROVED: '整室占用', RELEASED: '已解除', REPAIR_BLOCKED: '维修封锁',
}
type Source = {
  source: keyof typeof sourceNames; sourceId: string; action: string
  startAt: string; endAt: string | null; changedAt: string
}
const seatId = ref('')
const queried = ref('')
const sources = ref<Source[]>([])
const sourceError = ref('')
const sourceLoading = ref(false)
const sourceQuery = computed(() => new URLSearchParams({ seatId: seatId.value.trim(), date: date.value }).toString())
async function fetchSources() {
  if (!seatId.value.trim() || !date.value || sourceLoading.value) return
  const query = sourceQuery.value
  sourceLoading.value = true
  sourceError.value = ''
  try {
    sources.value = await request<Source[]>('/operations/seat-sources?' + query)
  } catch (failure) {
    sources.value = []
    sourceError.value = explain(failure)
  } finally {
    queried.value = query
    sourceLoading.value = false
  }
}
async function loadConfig(){
  try { max.value=(await request<{maxHours:number}>('/manage/seat-settings')).maxHours }
  catch(e){saveError.value=explain(e)}
}
async function save(){
  busy.value=true; saveError.value=notice.value=''
  try {await change('/manage/seat-settings','PUT',{maxHours:max.value});notice.value='预约时长已保存'}
  catch(e){saveError.value=explain(e)} finally {busy.value=false}
}
onMounted(async()=>{
  if(props.settings) void loadConfig()
  if(props.stats) {
    try { date.value=(await request<CampusTime>('/rooms/time')).date } catch { /* Default to campus calendar date. */ }
    await fetchStats()
  }
})
</script>
<template>
  <div class="page-title"><h1>预约运营</h1></div>
  <section v-if="stats" class="panel editor">
    <h2>座位使用统计</h2>
    <form class="actions" @submit.prevent="fetchStats"><label>统计日期<input v-model="date" type="date" required></label>
      <label>统计教室<select v-model="selectedRoom"><option value="">全部教室</option><option v-for="row in rows" :key="row.roomId" :value="row.roomId">{{row.roomName}}</option></select></label><button class="primary" :disabled="loading">查询统计</button></form>
    <p v-if="error" class="alert" role="alert">{{error}}</p><p v-else-if="loading" class="data-note">正在查询…</p>
    <div v-else-if="visibleRows.length" class="data-scroll"><table class="data-table"><thead><tr><th>教室</th><th>预约数</th><th>签到数</th><th>违约数</th><th>取消数</th></tr></thead>
    <tbody><tr v-for="row in visibleRows" :key="row.roomId"><td>{{row.roomName}}</td><td>{{row.reservations}}</td><td>{{row.checkedIn}}</td><td>{{row.violations}}</td><td>{{row.cancelled}}</td></tr></tbody></table></div>
    <p v-else class="data-note">当日无统计记录</p>
  </section>
  <section v-if="stats" class="panel editor">
    <h2>座位占用来源</h2>
    <form class="actions" @submit.prevent="fetchSources">
      <label>座位编号<input v-model="seatId" required maxlength="64"></label>
      <button class="primary" :disabled="!seatId.trim() || !date || sourceLoading">查询占用来源</button>
      <span class="data-note">{{ date }}</span>
    </form>
    <p v-if="sourceLoading" class="data-note" role="status">正在查询…</p>
    <template v-else-if="sourceQuery === queried">
      <p v-if="sourceError" class="alert" role="alert">{{ sourceError }}</p>
      <p v-else-if="!sources.length" class="data-note">该座位当日没有占用记录</p>
      <div v-else class="data-scroll">
        <table class="data-table">
          <thead><tr><th>来源</th><th>业务编号</th><th>动作</th><th>影响时段</th><th>记录时间</th></tr></thead>
          <tbody>
            <tr v-for="(source, index) in sources" :key="index">
              <td>{{ sourceNames[source.source] }}</td><td class="wrap">{{ source.sourceId }}</td>
              <td>{{ sourceActions[source.action] || source.action }}</td>
              <td>{{ campusTimestamp(source.startAt) }} 至 {{ source.endAt ? campusTimestamp(source.endAt) : '工单验收' }}</td>
              <td>{{ campusTimestamp(source.changedAt) }}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </template>
  </section>
  <form v-if="settings" class="panel editor" @submit.prevent="save"><h2>预约配置</h2>
    <label>单次最长预约时数<input v-model.number="max" type="number" min="1" max="24" required></label>
    <p v-if="saveError" role="alert" class="alert">{{saveError}}</p><p v-if="notice" role="status" class="feedback">{{notice}}</p>
    <div><button class="primary" :disabled="busy || max===null">保存配置</button></div>
  </form>
</template>
