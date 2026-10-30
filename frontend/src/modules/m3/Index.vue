<script setup>
import {RouterLink,RouterView} from 'vue-router';

const links=[
 {name:'m3-ticket-create',label:'创建报修'},
 {name:'m3-ticket-mine',label:'我的报修'},
 {name:'m3-ticket-assigned',label:'维修任务'},
 {name:'m3-ticket-manage',label:'工单管理'}
];
</script>

<template>
 <div class="m3-shell">
  <header class="m3-shell__header">
   <div>
    <p class="m3-shell__eyebrow">M3 物业服务</p>
    <h1>物业报修工单</h1>
   </div>
   <p>报修、派单、维修与验收的统一工作入口</p>
  </header>
  <nav class="m3-shell__nav" aria-label="M3 工单导航">
   <RouterLink v-for="link in links" :key="link.name" :to="{name:link.name}">
    {{link.label}}
   </RouterLink>
  </nav>
  <RouterView/>
 </div>
</template>

<style scoped>
.m3-shell__header{display:flex;align-items:flex-end;justify-content:space-between;gap:24px;padding:24px;background:#173753;color:white;border-radius:10px}
.m3-shell__header h1{margin:0}
.m3-shell__header p{margin:0;color:#c8d9e8}
.m3-shell__eyebrow{margin-bottom:4px!important;font-size:13px;letter-spacing:.08em;text-transform:uppercase}
.m3-shell__nav{display:flex;flex-wrap:wrap;gap:8px;margin:18px 0}
.m3-shell__nav a{padding:9px 14px;border:1px solid #c9d7e4;border-radius:6px;background:white;color:#24445f;text-decoration:none}
.m3-shell__nav a.router-link-active{background:#176da3;border-color:#176da3;color:white}
@media(max-width:650px){.m3-shell__header{display:block}.m3-shell__header>p{margin-top:10px}}
</style>
