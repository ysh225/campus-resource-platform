<script setup lang="ts">
import {onMounted,ref} from 'vue'
import {campusTimestamp, explain, request} from '../api'
type Entry={sequence:number;occurredAt:string;actor:string;action:string;type:string;id:string;detail:string}
const rows=ref<Entry[]>([]), type=ref(''), id=ref(''), error=ref(''), busy=ref(false)
async function load(){
  if(busy.value) return
  busy.value=true;error.value=''
  const query=new URLSearchParams()
  if(type.value) query.set('type',type.value.trim())
  if(id.value) query.set('id',id.value.trim())
  try{rows.value=await request<Entry[]>('/audit?'+query)}
  catch(e){error.value=explain(e)} finally{busy.value=false}
}
onMounted(load)
</script>
<template>
  <div class="page-title"><h1>操作审计</h1></div>
  <section class="panel editor"><form class="actions" @submit.prevent="load"><label>资源类型<input v-model="type"></label><label>业务编号<input v-model="id"></label><button class="primary" :disabled="busy">查询记录</button></form>
    <p v-if="error" class="alert" role="alert">{{error}}</p><p v-else-if="busy" class="data-note">正在查询…</p>
    <div v-else-if="rows.length" class="data-scroll"><table class="data-table"><thead><tr><th>时间</th><th>操作者</th><th>操作</th><th>资源</th><th>结果与详情</th></tr></thead>
      <tbody><tr v-for="a in rows" :key="a.sequence"><td>{{campusTimestamp(a.occurredAt)}}</td><td>{{a.actor}}</td><td>{{a.action}}</td><td>{{a.type}}<br><small>{{a.id}}</small></td><td class="wrap">{{a.detail}}</td></tr></tbody></table></div>
    <p v-else class="data-note">暂无匹配记录</p>
  </section>
</template>
