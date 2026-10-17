<script setup>
import {ref} from 'vue'; import {request} from '../shared/api';
const username=ref('student'),password=ref('student-dev'),message=ref(''),busy=ref(false);
async function login(){busy.value=true; try {const result=await request('/api/platform/auth/login',{method:'POST',body:JSON.stringify({username:username.value,password:password.value})}); sessionStorage.setItem('token',result.token);const me=await request('/api/platform/auth/me');message.value=`已登录：${me.username}，角色：${me.roles.join(', ')}`;}catch(e){message.value=e.message;}finally{busy.value=false;}}
async function logout(){try{await request('/api/platform/auth/logout',{method:'POST'});sessionStorage.removeItem('token');message.value='已退出';}catch(e){message.value=e.message;}}
</script>
<template><h1>开发登录</h1><p>仅在 dev profile 下启用，账号 student / student-dev。令牌一小时后失效，服务重启失效；正式认证与业务权限尚待实现。</p><form @submit.prevent="login"><label>用户名<input v-model="username" autocomplete="username" required></label><label>密码<input v-model="password" type="password" autocomplete="current-password" required></label><button :disabled="busy">登录</button><button type="button" @click="logout">退出</button></form><p role="status">{{message}}</p></template>
