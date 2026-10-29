<script setup>
import { computed, onBeforeUnmount, reactive, ref, watch } from 'vue';
import { addDays, beijingDate, buildApplication, formatTime, timeChoices } from '../domain.js';
const props = defineProps({ room: Object, rules: Object, api: Object, submission: Object });
const emit = defineEmits(['submitted']);
const saved = props.submission.state.attempt?.payload;
const original = saved?.roomId === props.room.id ? saved : null;
const form = reactive(original ? {
  date: original.startTime.slice(0, 10), start: original.startTime.slice(11, 16),
  end: original.endTime.slice(0, 10) === original.startTime.slice(0, 10) ? original.endTime.slice(11, 16) : '24:00',
  attendeeCount: original.attendeeCount, purpose: original.purpose
} : { date: beijingDate(), start: '', end: '', attendeeCount: '', purpose: '' });
const checking = ref(false), error = ref(''), preflight = ref(null), flow = ref(null), reviewed = ref(null);
let revision = 0;
const locked = computed(() => props.submission.state.pending || props.submission.unresolved());
const starts = computed(() => timeChoices(props.rules?.timeStepMinutes));
const ends = computed(() => timeChoices(props.rules?.timeStepMinutes, true).filter(t => t > form.start));
watch(form, () => { revision++; checking.value = false; preflight.value = null; flow.value = null; reviewed.value = null; error.value = ''; }, { flush: 'sync' });
onBeforeUnmount(() => { revision++; });

async function check() {
  error.value = ''; reviewed.value = null; preflight.value = null; flow.value = null;
  let payload;
  try { payload = buildApplication(form, props.room, props.rules); } catch (e) { error.value = e.message; return; }
  const current = ++revision;
  checking.value = true;
  const { roomId, purpose, ...checkBody } = payload;
  const results = await Promise.allSettled([props.api.check(roomId, checkBody), props.api.flow(roomId)]);
  if (current !== revision) return;
  checking.value = false;
  if (results[0].status === 'fulfilled') preflight.value = results[0].value;
  if (results[1].status === 'fulfilled') flow.value = results[1].value;
  error.value = results.filter(r => r.status === 'rejected').map(r => r.reason.message).join('；');
  if (preflight.value?.eligible && flow.value && !error.value) reviewed.value = payload;
}
async function submit() {
  if (!reviewed.value || locked.value) return;
  // Recheck local time at confirmation; the server independently revalidates all rules.
  try { buildApplication(form, props.room, props.rules); } catch (e) { error.value = e.message; reviewed.value = null; return; }
  try {
    const receipt = await props.submission.submit(reviewed.value);
    if (receipt) emit('submitted', receipt);
  } catch (e) { error.value = e.message; reviewed.value = null; }
}
</script>

<template>
  <section class="m2-card">
    <div class="m2-section-heading"><div><span class="m2-eyebrow">02 / 填写申请</span><h3>安排使用时段</h3></div><span class="m2-tag">北京时间 UTC+8</span></div>
    <p v-if="rules" class="m2-rule">每 {{ rules.timeStepMinutes }} 分钟一个时段 · 至少提前 {{ rules.minLeadMinutes }} 分钟 · 最长 {{ rules.maxDurationMinutes }} 分钟 · 最多提前 {{ rules.maxAdvanceDays }} 天</p>
    <form @submit.prevent="check">
      <fieldset :disabled="locked || !rules">
        <div class="m2-form-grid">
          <div><label for="m2-date">使用日期</label><input id="m2-date" v-model="form.date" type="date" :min="beijingDate()" :max="rules ? addDays(beijingDate(), rules.maxAdvanceDays) : undefined" required></div>
          <div><label for="m2-attendees">使用人数 <span class="m2-muted">/ 容量 {{ room.capacity }} 人</span></label><input id="m2-attendees" v-model="form.attendeeCount" type="number" min="1" :max="room.capacity" step="1" inputmode="numeric" placeholder="请输入人数" required></div>
          <div><label for="m2-start">开始时间</label><select id="m2-start" v-model="form.start" required><option value="">请选择</option><option v-for="time in starts" :key="time">{{ time }}</option></select></div>
          <div><label for="m2-end">结束时间</label><select id="m2-end" v-model="form.end" required><option value="">请选择</option><option v-for="time in ends" :key="time" :value="time">{{ time === '24:00' ? '24:00（当天结束）' : time }}</option></select></div>
        </div>
        <label for="m2-purpose">使用用途</label>
        <textarea id="m2-purpose" v-model="form.purpose" rows="3" placeholder="请说明课程、活动或会议内容" required aria-describedby="m2-purpose-hint"></textarea>
        <div id="m2-purpose-hint" class="m2-field-hint"><span>时段按 [开始, 结束) 计算，不支持跨开放日。</span><span>{{ [...form.purpose.trim()].length }} / 1000 字</span></div>
        <button class="m2-button" type="submit" :disabled="checking">{{ checking ? '正在核对条件与流程…' : '核对申请条件与审批流程' }}</button>
      </fieldset>
    </form>
    <div v-if="error" role="alert" class="m2-alert m2-alert-error">{{ error }}</div>
    <div v-if="preflight" class="m2-alert" :class="preflight.eligible ? 'm2-alert-success' : 'm2-alert-error'" role="status">
      <strong>{{ preflight.eligible ? '教室基础条件校验通过' : '暂不符合申请条件' }}</strong>
      <ul v-if="!preflight.eligible"><li v-for="violation in preflight.violations" :key="violation.code">{{ violation.message }}</li></ul>
      <p>尚未检查 M2 预约冲突、M1 座位预约和 M3 维修限制。校验通过不代表已获批或已占用教室。</p>
    </div>
    <div v-if="flow" class="m2-flow">
      <h3>审批流程 <span class="m2-tag">版本 {{ flow.version }}</span></h3>
      <p class="m2-muted">{{ flow.name }} · 总时限 {{ flow.totalTimeoutMinutes }} 分钟，最晚在使用开始前 {{ flow.approvalCutoffMinutes }} 分钟截止。</p>
      <ol class="m2-timeline"><li v-for="step in flow.steps" :key="step.stepNumber"><span class="m2-step-number">{{ step.stepNumber }}</span><div><strong>{{ step.name }}</strong><p>{{ step.approverName }} <span class="m2-muted">· 环节时限 {{ step.timeoutMinutes }} 分钟</span></p></div></li></ol>
    </div>
    <div v-if="reviewed" class="m2-confirm" aria-live="polite">
      <span class="m2-eyebrow">03 / 确认提交</span><h3>请核对这次申请</h3>
      <p><strong>{{ room.name }}</strong> · {{ reviewed.attendeeCount }} 人</p>
      <p>{{ formatTime(reviewed.startTime) }} — {{ formatTime(reviewed.endTime) }}</p>
      <p class="m2-purpose">{{ reviewed.purpose }}</p>
      <p class="m2-small m2-muted">提交后进入待审批；服务端会再次校验条件并确定最终流程。当前尚不支持撤销，请确认后提交。</p>
      <button class="m2-button" :disabled="locked" @click="submit">{{ submission.state.pending ? '正在提交，请勿关闭页面…' : '确认提交申请' }}</button>
    </div>
  </section>
</template>
