<script setup lang="ts">
import {computed, onMounted, ref, watch} from 'vue'
import {change,explain,request} from '../api'
import RoomPicker from './RoomPicker.vue'
import { roomAddress, type RoomOption } from '../rooms'

type Assignment={id:number;username:string;role:string;scope:string;scopeValue:string|null}
type GrantRoom = RoomOption & {enabled:boolean}
type Catalog={rooms:GrantRoom[];permissions:string[];roles:{name:string;displayName?:string;permissions:string[]}[];accounts:{username:string;displayName:string;department:string}[];grants:Assignment[]}
const labels: Record<string,string>={SEAT_BOOK:'个人座位预约',ROOM_MANAGE:'教室与座位管理',OPERATIONS_READ:'运营统计',SETTINGS_MANAGE:'预约配置',AUTH_MANAGE:'角色授权',ROOM_APPLY:'教室申请',DEPT_APPROVE:'院系初审',VENUE_APPROVE:'场地终审',AUDIT_READ:'操作审计',REPAIR_DISPATCH:'物业派单',REPAIR_WORK:'维修处理'}
const scopes:Record<string,string>={ALL:'全校',DEPARTMENT:'指定院系',ROOM:'指定教室'}
const catalog=ref<Catalog>(), name=ref(''), permissions=ref<string[]>([])
const username=ref(''), role=ref(''), scope=ref('DEPARTMENT'), value=ref(''), filterUser=ref('')
const error=ref(''), notice=ref(''), busy=ref(false)
const grantRooms = computed(() => catalog.value?.rooms.filter(room => room.enabled) ?? [])
const roomNames = computed(() => new Map(catalog.value?.rooms.map(room => [room.id, room]) ?? []))
const accountNames = computed(() => new Map(catalog.value?.accounts.map(a => [a.username, a.displayName]) ?? []))
watch(scope, () => { value.value = '' }, {flush:'sync'})
function roleLabel(key: string) {
  return catalog.value?.roles.find(role => role.name === key)?.displayName || key
}
function scopeName(grant: Assignment) {
  if (grant.scope === 'ALL') return '全校'
  if (grant.scope !== 'ROOM') return grant.scopeValue || '指定院系'
  const room = roomNames.value.get(grant.scopeValue || '')
  return room ? room.name + (room.building ? ' · ' + roomAddress(room) : '') : '历史教室'
}
async function load() {
  catalog.value=await request<Catalog>('/access/catalog')
  if(!username.value) username.value=catalog.value.accounts[0]?.username || ''
  if(!role.value) role.value=catalog.value.roles[0]?.name || ''
}
async function perform(fn:()=>Promise<void>) {
  if (busy.value) return
  busy.value=true; error.value=notice.value=''
  try { await fn() } catch(e){error.value=explain(e)} finally {busy.value=false}
}
function createRole(){
  if(!permissions.value.length) {error.value='请至少选择一项权限'; return}
  void perform(async()=>{
    await change('/access/roles','POST',{name:name.value.trim(),permissions:permissions.value})
    await load(); role.value=name.value.trim(); name.value=''; permissions.value=[]; notice.value='角色已创建'
  })
}
function grant(){
  void perform(async()=>{
    await change('/access/grants','POST',{username:username.value,role:role.value,scope:scope.value,scopeValue:scope.value==='ALL'?'':value.value.trim()})
    await load(); notice.value='授权已保存'
  })
}
function revoke(g:Assignment){
  if(!window.confirm('确定撤销 '+(accountNames.value.get(g.username)||g.username)+' 的 '+roleLabel(g.role)+' 授权？')) return
  void perform(async()=>{
    await change('/access/grants/'+encodeURIComponent(g.id),'DELETE')
    await load(); notice.value='授权已撤销'
  })
}
onMounted(()=>perform(load))
</script>
<template>
  <div class="page-title"><h1>角色授权</h1><button :disabled="busy" class="quiet" @click="perform(load)">刷新</button></div>
  <p v-if="error" role="alert" class="alert">{{error}}</p><p v-if="notice" role="status" class="feedback">{{notice}}</p>
  <template v-if="catalog">
    <form class="panel editor" @submit.prevent="createRole"><h2>新建角色</h2>
      <label>角色名称<input v-model.trim="name" required maxlength="64"></label>
      <fieldset class="choices"><legend>角色权限</legend><label v-for="p in catalog.permissions" :key="p" class="choice"><input type="checkbox" v-model="permissions" :value="p">{{labels[p]||p}}</label></fieldset>
      <div><button class="primary" :disabled="busy">创建角色</button></div>
    </form>
    <form class="panel editor" @submit.prevent="grant"><h2>授予角色</h2>
      <div class="form-grid">
        <label>成员账号<select v-model="username" required><option v-for="a in catalog.accounts" :key="a.username" :value="a.username">{{a.displayName}} · {{a.username}}</option></select></label>
        <label>角色<select v-model="role" required><option v-for="r in catalog.roles" :key="r.name" :value="r.name">{{r.displayName || r.name}}</option></select></label>
        <label>数据范围<select v-model="scope"><option v-for="(label,key) in scopes" :key="key" :value="key">{{label}}</option></select></label>
        <label v-if="scope==='DEPARTMENT'">院系<input v-model.trim="value" required></label>
        <RoomPicker v-if="scope==='ROOM'" v-model="value" :rooms="grantRooms" label="授权教室" :disabled="busy" />
      </div>
      <p class="data-note" v-if="role">此角色权限：{{catalog.roles.find(r=>r.name===role)?.permissions.map(p=>labels[p]||p).join('、')}}</p>
      <div><button class="primary" :disabled="busy">确认授权</button></div>
    </form>
    <section class="panel editor"><h2>授权记录</h2>
      <label>筛选成员<input v-model.trim="filterUser" placeholder="姓名或账号"></label>
      <div class="data-scroll"><table class="data-table"><thead><tr><th>账号</th><th>角色</th><th>数据范围</th><th>操作</th></tr></thead>
        <tbody><tr v-for="g in catalog.grants.filter(gr=>gr.username.includes(filterUser) || accountNames.get(gr.username)?.includes(filterUser))" :key="g.id">
        <td>{{accountNames.get(g.username) || g.username}}</td><td>{{roleLabel(g.role)}}</td><td>{{scopeName(g)}}</td>
        <td><button class="quiet danger" :disabled="busy" @click="revoke(g)">撤销授权</button></td></tr></tbody>
      </table></div>
    </section>
  </template>
</template>
