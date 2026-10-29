<script setup>
import { ref } from 'vue';
defineProps({ busy: Boolean, error: String, recoverable: Boolean });
const emit = defineEmits(['login', 'restore']);
const username = ref('');
const password = ref('');
function login() {
  emit('login', { username: username.value.trim(), password: password.value });
  password.value = '';
}
</script>

<template>
  <div class="m2-login-grid">
    <div class="m2-intro">
      <span class="m2-eyebrow">ROOM APPLICATION · M2</span>
      <h2>为下一次课堂与交流，<br>找到合适的空间。</h2>
      <p>查询教室开放时间，了解申请条件，<br>核对审批流程后提交整教室申请。</p>
      <ol class="m2-intro-steps">
        <li><span>01</span> 查找教室 <small>按楼栋、容量筛选</small></li>
        <li><span>02</span> 核对条件 <small>查看开放时间与审批流程</small></li>
        <li><span>03</span> 提交申请 <small>获取申请编号与提交回执</small></li>
      </ol>
    </div>
    <section class="m2-card m2-login">
      <span class="m2-eyebrow">开始使用</span>
      <h2>M2 账号登录</h2>
      <p class="m2-muted">使用 M2 服务已配置的账号。</p>
      <div v-if="error" class="m2-alert m2-alert-error" role="alert">{{ error }}</div>
      <button v-if="recoverable" class="m2-button m2-button-secondary" :disabled="busy" @click="emit('restore')">重试恢复当前会话</button>
      <form @submit.prevent="login">
        <label for="m2-username">账号</label>
        <input id="m2-username" v-model="username" name="username" autocomplete="username" maxlength="64" pattern="[A-Za-z0-9_.\-]+" placeholder="请输入 M2 账号" required :disabled="busy">
        <label for="m2-password">密码</label>
        <input id="m2-password" v-model="password" name="password" type="password" autocomplete="current-password" placeholder="请输入密码" required :disabled="busy">
        <button class="m2-button m2-button-wide" type="submit" :disabled="busy">{{ busy ? '正在连接…' : '登录并查询教室' }} <span aria-hidden="true">→</span></button>
      </form>
      <p class="m2-small m2-muted">当前为 M2 独立开发阶段，与平台开发登录使用不同会话。账号及密码由后端开发环境配置。</p>
    </section>
  </div>
</template>
