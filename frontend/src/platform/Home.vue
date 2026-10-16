<script setup>
import {ref} from 'vue';
import {request} from '../shared/api';
const results=ref([]); const loading=ref(false);
async function check(){loading.value=true; results.value=await Promise.all(['platform','m1','m2','m3'].map(async name=>{try { const data=await request(`/api/${name}/ping`); return `${name}: ${data.service} / ${data.version}`; } catch(e){return `${name}: ${e.message}`;}})); loading.value=false;}
</script>
<template><h1>从这里开始协作</h1><p>三个业务组共享前端、接口规范与部署环境，各自维护模块目录。</p><section><h2>连接检查</h2><button @click="check" :disabled="loading">{{loading?'检查中…':'检查四个后端服务'}}</button><ul><li v-for="item in results" :key="item">{{item}}</li></ul></section><section><h2>当前范围</h2><p>骨架提供服务连接、开发登录、数据库迁移和构建流水线。业务页面、正式 RBAC 与部署发布机制按任务逐步实现。</p></section></template>
