<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { campusDate, change, explain, request, type CampusTime } from '../api'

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
  <form v-if="settings" class="panel editor" @submit.prevent="save"><h2>预约配置</h2>
    <label>单次最长预约时数<input v-model.number="max" type="number" min="1" max="24" required></label>
    <p v-if="saveError" role="alert" class="alert">{{saveError}}</p><p v-if="notice" role="status" class="feedback">{{notice}}</p>
    <div><button class="primary" :disabled="busy || max===null">保存配置</button></div>
  </form>
</template>
