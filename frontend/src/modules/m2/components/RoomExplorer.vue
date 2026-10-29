<script setup>
import { computed, nextTick, onBeforeUnmount, onMounted, reactive, ref } from 'vue';
import { canApplyToRoom, openingSchedule } from '../domain.js';
import ApplicationForm from './ApplicationForm.vue';
const props = defineProps({ api: Object, user: Object, eligibility: Object, rules: Object, submission: Object });
const emit = defineEmits(['submitted']);
const filters = reactive({ buildingCode: '', minCapacity: '', includeDisabled: false });
const data = ref(null), loading = ref(false), error = ref('');
const selected = ref(null), detail = ref(null), detailError = ref(''), detailLoading = ref(false), heading = ref(null);
let searchVersion = 0, detailVersion = 0;
let applied = { buildingCode: '', minCapacity: '', includeDisabled: false };
let lastPage = 1;
const canApply = computed(() => canApplyToRoom(detail.value?.room, props.eligibility, props.user));
async function search(page = 1, apply = false) {
  if (apply) {
    const capacity = filters.minCapacity === '' ? '' : Number(filters.minCapacity);
    if (capacity !== '' && (!Number.isInteger(capacity) || capacity < 1 || capacity > 10000)) {
      error.value = '最低容量须为 1～10000 的整数。'; return;
    }
    applied = { buildingCode: filters.buildingCode.trim(), minCapacity: capacity, includeDisabled: filters.includeDisabled };
  }
  const version = ++searchVersion;
  lastPage = page; loading.value = true; error.value = ''; data.value = null;
  try { const response = await props.api.rooms({ ...applied, page, size: 6 }); if (version === searchVersion) data.value = response; }
  catch (e) { if (version === searchVersion) error.value = e.message; }
  finally { if (version === searchVersion) loading.value = false; }
}
function reset() { Object.assign(filters, { buildingCode: '', minCapacity: '', includeDisabled: false }); search(1, true); }
async function select(id) {
  const version = ++detailVersion;
  selected.value = id; detail.value = null; detailError.value = ''; detailLoading.value = true;
  try { const response = await props.api.room(id); if (version === detailVersion) detail.value = response; }
  catch (e) { if (version === detailVersion) detailError.value = e.message; }
  finally {
    if (version === detailVersion) { detailLoading.value = false; await nextTick(); heading.value?.focus(); }
  }
}
function back() { detailVersion++; selected.value = null; detail.value = null; }
onMounted(() => search());
onBeforeUnmount(() => { searchVersion++; detailVersion++; });
</script>

<template>
  <div v-if="!selected">
    <section class="m2-card">
      <div class="m2-section-heading"><div><span class="m2-eyebrow">01 / 查找空间</span><h2>选择适合的教室</h2></div><span class="m2-tag">按权限展示</span></div>
      <form class="m2-search-form" @submit.prevent="search(1, true)">
        <div><label for="m2-building">楼栋编码</label><input id="m2-building" v-model="filters.buildingCode" maxlength="64" placeholder="输入完整编码，留空查全部"></div>
        <div><label for="m2-capacity">最低容量</label><input id="m2-capacity" v-model="filters.minCapacity" type="number" min="1" max="10000" step="1" placeholder="不限人数"></div>
        <div class="m2-search-actions"><button class="m2-button" type="submit">查询教室</button><button class="m2-button m2-button-secondary" type="button" @click="reset">重置</button></div>
        <label class="m2-checkbox"><input v-model="filters.includeDisabled" type="checkbox">包含已停用教室</label>
      </form>
    </section>
    <div class="m2-result-heading"><h3>教室列表</h3><span class="m2-muted" aria-live="polite">{{ loading ? '正在查询…' : data ? `共 ${data.total} 间教室` : '查询未完成' }}</span></div>
    <div v-if="error" class="m2-alert m2-alert-error" role="alert">{{ error }} <button class="m2-button m2-button-secondary" @click="search(lastPage)">重试查询</button></div>
    <div v-if="loading" class="m2-room-grid" aria-busy="true" aria-label="正在加载教室"><div v-for="i in 4" :key="i" class="m2-skeleton"><div></div><div></div><div></div></div></div>
    <div v-else-if="data?.items.length === 0" class="m2-empty"><span class="m2-empty-symbol" aria-hidden="true">⌕</span><h3>没有符合条件的教室</h3><p>请调整楼栋编码、容量或停用条件后重新查询。</p><button class="m2-button m2-button-secondary" @click="reset">清空筛选</button></div>
    <div v-else-if="data" class="m2-room-grid">
      <article v-for="room in data.items" :key="room.id" class="m2-room-card" :class="{ 'is-disabled': !room.enabled }">
        <div class="m2-room-top"><span class="m2-room-number">{{ room.roomNumber }}</span><span class="m2-tag" :class="room.enabled ? 'm2-tag-green' : 'm2-tag-gray'">{{ room.enabled ? '已启用' : '已停用' }}</span></div>
        <h3>{{ room.name }}</h3><p class="m2-muted">{{ room.buildingName }} · {{ room.buildingCode }}</p>
        <div class="m2-room-meta"><span><strong>{{ room.capacity }}</strong> 人容量</span><span>{{ room.accessScope === 'CAMPUS' ? '全校范围' : '院系范围' }}</span></div>
        <button class="m2-button m2-button-secondary m2-button-wide" @click="select(room.id)">查看详情与开放时间 <span aria-hidden="true">→</span></button>
      </article>
    </div>
    <div v-if="data && data.total > 0" class="m2-pagination" aria-label="教室分页"><button class="m2-button m2-button-secondary" :disabled="data.page <= 1" @click="search(data.page - 1)">上一页</button><span>第 {{ data.page }} / {{ Math.max(1, Math.ceil(data.total / data.size)) }} 页</span><button class="m2-button m2-button-secondary" :disabled="data.page * data.size >= data.total" @click="search(data.page + 1)">下一页</button></div>
  </div>
  <div v-else>
    <button class="m2-button m2-button-link" :disabled="submission?.state.pending" @click="back">← 返回教室列表</button>
    <h2 ref="heading" tabindex="-1" class="m2-detail-heading">{{ detail?.room.name || '教室详情' }}</h2>
    <div v-if="detailLoading" class="m2-empty" role="status">正在读取教室详情…</div>
    <div v-if="detailError" class="m2-alert m2-alert-error" role="alert">{{ detailError }} <button class="m2-button m2-button-secondary" @click="select(selected)">重试加载详情</button></div>
    <template v-if="detail">
      <section class="m2-card">
        <div class="m2-section-heading"><p>{{ detail.room.buildingName }} · {{ detail.room.roomNumber }} 室 · {{ detail.room.capacity }} 人</p><span class="m2-tag">{{ detail.room.accessScope === 'CAMPUS' ? '全校范围' : '院系范围' }}</span></div>
        <h3>每周开放时间</h3><div class="m2-schedule"><div v-for="day in openingSchedule(detail.openingWindows)" :key="day.day"><span>{{ day.day }}</span><strong>{{ day.hours }}</strong></div></div>
        <p class="m2-small m2-muted">北京时间。24:00 为当日结束；多个开放时段之间的空档不可跨越。</p>
      </section>
      <div v-if="!canApply" class="m2-alert" role="status">{{ !detail.room.enabled ? '该教室已停用，当前无法申请。' : !eligibility ? '申请资格尚未加载，请先重试加载资格与规则。' : !eligibility.eligibleToApply ? '当前账号没有申请权限，可查看教室与开放时间。' : '该教室仅允许所属院系申请；审批查询范围不授予申请权限。' }}</div>
      <div v-else-if="!submission || !rules" class="m2-alert">申请准备信息尚未就绪，请先处理页面上方的加载提示。</div>
      <ApplicationForm v-else-if="submission.state.attempt?.status !== 'success'" :key="detail.room.id" :room="detail.room" :rules="rules" :api="api" :submission="submission" @submitted="emit('submitted', $event)" />
      <div v-else class="m2-alert">请先在页面上方确认上一笔提交结果，或在“提交回执”中选择发起另一份申请。</div>
    </template>
  </div>
</template>
