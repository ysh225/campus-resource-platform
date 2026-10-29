<script setup>
import { computed, onBeforeUnmount, onMounted, reactive, ref, shallowRef, watch } from 'vue';
import { createM2Api } from './api.js';
import { createSubmission } from './submission.js';
import { formatTime } from './domain.js';
import LoginPanel from './components/LoginPanel.vue';
import RoomExplorer from './components/RoomExplorer.vue';
import ReceiptPanel from './components/ReceiptPanel.vue';
import PendingPanel from './components/PendingPanel.vue';
import './m2.css';

const user = ref(null), eligibility = ref(null), rules = ref(null), submission = shallowRef(null);
const view = ref('rooms'), authBusy = ref(false), authError = ref(''), recoverable = ref(false);
const infoBusy = ref(false), infoError = ref(''), actionError = ref(''), submissionError = ref('');
const logoutBusy = ref(false), explorerVersion = ref(0);
let generation = 0, infoVersion = 0;
const tabs = [{ id: 'rooms', name: '教室查询' }, { id: 'receipt', name: '提交回执' },
  { id: 'records', name: '申请记录', pending: true }, { id: 'approval', name: '审批中心', pending: true },
  { id: 'space', name: '空间管理', pending: true }];
const canStart = computed(() => !!submission.value && !submission.value.state.pending && !submission.value.unresolved());
const api = createM2Api({ storage: sessionStorage, onUnauthorized() {
  generation++; infoVersion++;
  user.value = null; eligibility.value = null; rules.value = null; submission.value = null;
  authBusy.value = false; recoverable.value = false;
  authError.value = 'M2 会话已失效，请重新登录。未确认的提交信息将按账号保留，可登录原账号后重试。';
} });

async function loadInfo() {
  const current = ++infoVersion, session = generation;
  infoBusy.value = true; infoError.value = ''; eligibility.value = null; rules.value = null;
  const results = await Promise.allSettled([api.eligibility(), api.options()]);
  if (current !== infoVersion || session !== generation) return;
  if (results[0].status === 'fulfilled') eligibility.value = results[0].value;
  if (results[1].status === 'fulfilled') rules.value = results[1].value;
  infoError.value = results.filter(r => r.status === 'rejected').map(r => r.reason.message).join('；');
  infoBusy.value = false;
}
async function restore() {
  const current = ++generation;
  authBusy.value = true; authError.value = '';
  try {
    const identity = await api.me();
    if (current !== generation) return;
    user.value = identity; view.value = 'rooms'; actionError.value = ''; submissionError.value = '';
    try {
      submission.value = createSubmission({ userId: identity.userId, storage: sessionStorage, send: api.submit, reactive });
      if (submission.value.state.receipt) view.value = 'receipt';
    } catch (e) { submissionError.value = e.message; }
    recoverable.value = false;
    await loadInfo();
  } catch (e) {
    if (current === generation) { authError.value = e.message; recoverable.value = !!api.getToken(); }
  } finally { if (current === generation) authBusy.value = false; }
}
async function login(credentials) {
  if (authBusy.value) return;
  if (new TextEncoder().encode(credentials.password).length > 72) { authError.value = '密码 UTF-8 长度不能超过 72 字节。'; return; }
  authBusy.value = true; authError.value = '';
  try { const session = await api.login(credentials); api.saveToken(session.token); await restore(); }
  catch (e) { authError.value = e.message; }
  finally { authBusy.value = false; }
}
async function logout() {
  if (logoutBusy.value || submission.value?.state.pending) return;
  logoutBusy.value = true; actionError.value = '';
  try {
    await api.logout(); api.clearToken(); generation++; infoVersion++;
    user.value = null; eligibility.value = null; rules.value = null; submission.value = null;
    authError.value = ''; recoverable.value = false;
  } catch (e) { actionError.value = `退出请求未完成：${e.message}`; }
  finally { logoutBusy.value = false; }
}
function submitted(receipt) {
  if (receipt.applicantId === user.value?.userId) { view.value = 'receipt'; actionError.value = ''; }
}
// Submission can outlive a form (navigation or recovery). The session owns the receipt.
watch(() => submission.value?.state.receipt, receipt => { if (receipt) submitted(receipt); });
async function retry() {
  const manager = submission.value;
  if (!manager || manager.state.pending) return;
  actionError.value = '';
  try { const result = await manager.submit(manager.state.attempt.payload); if (result) submitted(result); }
  catch (e) { if (manager === submission.value) actionError.value = e.message; }
}
function startNew() {
  try { submission.value.startNew(); explorerVersion.value++; view.value = 'rooms'; actionError.value = ''; }
  catch (e) { actionError.value = e.message; }
}
onMounted(() => { if (api.getToken()) restore(); });
onBeforeUnmount(() => { generation++; infoVersion++; });
</script>

<template>
  <div class="m2-workspace">
    <div class="m2-page-heading"><div><div class="m2-eyebrow">校园空间 / M2</div><h1>整教室预约与审批</h1><p>查询空间、提交申请、了解审批安排。</p></div><span class="m2-phase"><i></i> 独立模块阶段</span></div>
    <LoginPanel v-if="!user" :busy="authBusy" :error="authError" :recoverable="recoverable" @login="login" @restore="restore" />
    <template v-else>
      <div class="m2-account"><div class="m2-avatar" aria-hidden="true">{{ user.displayName.slice(0, 1) }}</div><div><strong>{{ user.displayName }}</strong><p>{{ user.departmentId }} <span class="m2-divider">/</span> {{ eligibility ? eligibility.eligibleToApply ? '具备申请资格' : '仅查询 / 无申请权限' : '资格正在核对' }}</p></div><button class="m2-button m2-button-secondary" :disabled="logoutBusy || submission?.state.pending" @click="logout">{{ logoutBusy ? '正在退出…' : '退出 M2' }}</button></div>
      <div class="m2-nav" aria-label="M2 功能导航"><button v-for="tab in tabs" :key="tab.id" class="m2-nav-item" :class="{ active: view === tab.id }" :aria-current="view === tab.id ? 'page' : undefined" :disabled="submission?.state.pending" @click="view = tab.id">{{ tab.name }}<span v-if="tab.pending" class="m2-nav-dot" aria-label="待接入"></span></button></div>
      <div class="m2-scope-note">当前仅处理 M2 独立申请，尚未接入跨模块占用及维修校验。提交申请不代表教室已被预约。</div>
      <div v-if="infoBusy" class="m2-alert" role="status">正在加载申请资格与规则…</div>
      <div v-if="infoError" class="m2-alert m2-alert-error" role="alert">{{ infoError }} <button class="m2-button m2-button-secondary" :disabled="infoBusy" @click="loadInfo">重试资格与规则</button></div>
      <div v-if="submissionError" class="m2-alert m2-alert-error" role="alert">{{ submissionError }}</div>
      <div v-if="actionError" class="m2-alert m2-alert-error" role="alert">{{ actionError }}</div>
      <div v-if="submission?.state.storageWarning" class="m2-alert" role="status">{{ submission.state.storageWarning }}</div>
      <section v-if="submission?.unresolved()" class="m2-card m2-recovery" aria-live="polite">
        <span class="m2-eyebrow">提交结果确认</span><h3>{{ submission.state.pending ? '申请正在提交，请稍候' : '上一笔申请的结果尚未确认' }}</h3>
        <p v-if="submission.state.error" role="alert">{{ submission.state.error }}</p>
        <p>教室编号：{{ submission.state.attempt.payload.roomId }}</p><p>{{ formatTime(submission.state.attempt.payload.startTime) }} — {{ formatTime(submission.state.attempt.payload.endTime) }} · {{ submission.state.attempt.payload.attendeeCount }} 人</p>
        <p>原申请已保存在当前标签页。请使用原内容重试，以找回回执；确认前暂不能提交另一份申请。</p>
        <button class="m2-button" :disabled="submission.state.pending" @click="retry">{{ submission.state.pending ? '正在确认…' : '使用原申请重试并获取回执' }}</button>
      </section>
      <RoomExplorer v-if="view === 'rooms'" :key="`${user.userId}:${explorerVersion}`" :api="api" :user="user" :eligibility="eligibility" :rules="rules" :submission="submission" @submitted="submitted" />
      <ReceiptPanel v-else-if="view === 'receipt'" :receipt="submission?.state.receipt" :can-start="canStart" @new="startNew" />
      <PendingPanel v-else :view="view" :eligibility="eligibility" />
    </template>
    <div class="m2-footer"><span>校园资源服务平台 · M2</span><span>所有时间以北京时间为准</span></div>
  </div>
</template>
