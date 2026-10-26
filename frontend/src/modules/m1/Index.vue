<script setup>
import { onBeforeUnmount, reactive, ref, watch, nextTick } from 'vue';
import SeatList from './components/SeatList.vue';
import { createSeatQuery } from './seatQuery.js';
import { createReservation } from './reservation.js';
import MyReservations from './components/MyReservations.vue';

// M1-FE-01：后续由空间接口传入真实教室，不内置示例业务数据。
const props = defineProps({
  rooms: { type: Array, default: () => [] },
  loadSeats: { type: Function, default: null },
  createBooking: { type: Function, default: null },
  loadMyReservations: { type: Function, default: null }
});
const view = ref('search');
const confirmHeading = ref(null);
const booking = createReservation((payload) => {
  if (!props.createBooking) {
    const error = new Error('预约接口尚未接入，暂时无法提交预约。');
    error.definitive = true;
    throw error;
  }
  return props.createBooking(payload);
});
const bookingState = booking.state;
watch(() => bookingState.result, (result) => {
  if (result) { query.reset(); view.value = 'mine'; }
});
function roomLabel(room) {
  return [room.buildingName, room.name].filter(Boolean).join(' · ') || '教室名称待确认';
}
async function selectSeat(seat) {
  booking.select(seat, queryState.lastQuery);
  await nextTick();
  confirmHeading.value?.focus();
}
const query = createSeatQuery((filters) => {
  if (!props.loadSeats) throw new Error('座位查询接口尚未接入，暂时无法查询。接入后可重试。');
  return props.loadSeats(filters);
});
const queryState = query.state;
onBeforeUnmount(query.reset);
const emit = defineEmits(['search']);
function today() {
  const parts = new Intl.DateTimeFormat('en-US', {
    timeZone: 'Asia/Shanghai', year: 'numeric', month: '2-digit', day: '2-digit'
  }).formatToParts(new Date());
  const value = (type) => parts.find((part) => part.type === type).value;
  return `${value('year')}-${value('month')}-${value('day')}`;
}
const filters = reactive({ roomId: '', date: today(), start: '', end: '', socket: 'any' });
const hours = Array.from({ length: 24 }, (_, i) => `${String(i).padStart(2, '0')}:00`);
const error = ref('');
const confirmation = ref('');
function clearFeedback() {
  booking.clear();
  error.value = '';
  confirmation.value = '';
  query.reset();
}
function reset() {
  Object.assign(filters, { roomId: '', date: today(), start: '', end: '', socket: 'any' });
  clearFeedback();
}
function submit() {
  if (queryState.loading || bookingState.pending) return;
  clearFeedback();
  if (!filters.roomId || !filters.date || !filters.start || !filters.end) {
    error.value = '请选择教室、日期、开始时间和结束时间。';
    return;
  }
  if (!hours.includes(filters.start) || !hours.includes(filters.end) || filters.end <= filters.start) {
    error.value = '请选择整点时段，结束时间必须晚于开始时间。';
    return;
  }
  const startTime = `${filters.date}T${filters.start}:00+08:00`;
  if (filters.date < today() || new Date(startTime).getTime() <= Date.now()) {
    error.value = '开始时间必须晚于当前时间（北京时间）。';
    return;
  }
  const criteria = {
    roomId: filters.roomId || undefined, startTime,
    endTime: `${filters.date}T${filters.end}:00+08:00`,
    hasSocket: filters.socket === 'required' ? true : undefined
  };
  emit('search', { ...criteria });
  confirmation.value = `查询条件：${filters.date} ${filters.start}–${filters.end}，${filters.socket === 'required' ? '仅带插座' : '插座不限'}。`;
  query.search(criteria);
}
</script>

<template>
  <h1>自习座位预约</h1>
  <div class="actions" aria-label="M1 页面切换">
    <button type="button" :disabled="bookingState.pending" :aria-pressed="view === 'search'" @click="view = 'search'">查询座位</button>
    <button type="button" :disabled="bookingState.pending" :aria-pressed="view === 'mine'" @click="view = 'mine'">我的预约</button>
  </div>
  <MyReservations v-if="view === 'mine'" :load="loadMyReservations" :receipt="bookingState.result" />
  <template v-else>
  <section aria-labelledby="m1-filter-title">
    <h2 id="m1-filter-title">筛选座位</h2>
    <p class="hint">选择教室和自习时段。时间均为北京时间，以整点小时为单位。</p>
    <form @submit.prevent="submit" @input="clearFeedback" @change="clearFeedback">
      <fieldset :disabled="bookingState.pending" class="filter-fields">
      <div class="filter-grid">
        <label for="m1-room">教室
          <select id="m1-room" v-model="filters.roomId" required :aria-describedby="rooms.length ? undefined : 'm1-room-help'">
            <option disabled value="">请选择教室</option>
            <option v-for="room in rooms" :key="room.id" :value="room.id">{{ roomLabel(room) }}</option>
          </select>
        </label>
        <label for="m1-date">日期
          <input id="m1-date" v-model="filters.date" type="date" :min="today()" required>
        </label>
        <label for="m1-start">开始时间
          <select id="m1-start" v-model="filters.start" required>
            <option disabled value="">请选择开始时间</option>
            <option v-for="hour in hours" :key="hour" :value="hour">{{ hour }}</option>
          </select>
        </label>
        <label for="m1-end">结束时间
          <select id="m1-end" v-model="filters.end" required>
            <option disabled value="">请选择结束时间</option>
            <option v-for="hour in hours" :key="hour" :value="hour">{{ hour }}</option>
          </select>
        </label>
        <label for="m1-socket">插座条件
          <select id="m1-socket" v-model="filters.socket">
            <option value="any">不限</option>
            <option value="required">仅带插座</option>
          </select>
        </label>
      </div>
      <p v-if="!rooms.length" id="m1-room-help" class="hint">教室列表待接入，暂不能选择具体教室。</p>
      <p class="hint">查询接口、开放时间和预约时长配置待接入。</p>
      <p v-if="error" role="alert" class="error">{{ error }}</p>
      <div class="actions">
        <button type="submit" :disabled="queryState.loading">{{ queryState.loading ? '查询中…' : '查询座位' }}</button>
        <button type="button" class="secondary" @click="reset">重置</button>
      </div>
      <p v-if="confirmation" role="status">{{ confirmation }}</p>
      </fieldset>
    </form>
  </section>
  <SeatList :seats="queryState.seats" :loading="queryState.loading" :error="queryState.error"
    :selection-disabled="bookingState.pending || bookingState.uncertain" @retry="booking.clear(); query.retry()" @select="selectSeat" />
  <section v-if="bookingState.selected" aria-labelledby="reservation-confirm-title" :aria-busy="bookingState.pending">
    <h2 id="reservation-confirm-title" ref="confirmHeading" tabindex="-1">确认预约</h2>
    <p>教室：{{ roomLabel(rooms.find(room => room.id === filters.roomId) || {}) }}</p>
    <p>座位：{{ bookingState.selected.seatNo }}</p>
    <p>北京时间：{{ bookingState.selected.startTime }} 至 {{ bookingState.selected.endTime }}</p>
    <p>插座：{{ bookingState.selected.hasSocket === true ? '带插座' : bookingState.selected.hasSocket === false ? '无插座' : '信息待确认' }}</p>
    <div class="actions">
      <button type="button" :disabled="bookingState.pending || bookingState.uncertain" @click="booking.submit">{{ bookingState.pending ? '提交中…' : '确认提交预约' }}</button>
      <button type="button" :disabled="bookingState.pending" class="secondary" @click="booking.clear">返回选择</button>
    </div>
  </section>
  <p v-if="bookingState.error" role="alert" class="error">{{ bookingState.error }}</p>
  <button v-if="bookingState.uncertain" type="button" @click="view = 'mine'">查看我的预约，确认结果</button>
  </template>
</template>

<style scoped>
h2 { margin: 0; font-size: 20px; }
.filter-fields { border: 0; padding: 0; margin: 0; min-width: 0; }
.hint { color: #526477; font-size: 14px; }
.filter-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(180px, 1fr)); gap: 16px; }
label { margin: 0; min-width: 0; font-weight: 600; }
input, select { display: block; width: 100%; max-width: 100%; min-width: 0; margin-top: 6px; padding: 10px; border: 1px solid #aab9c9; border-radius: 5px; font: inherit; color: #203047; background: white; }
input:focus-visible, select:focus-visible, button:focus-visible { outline: 3px solid #176da3; outline-offset: 3px; }
.actions { display: flex; flex-wrap: wrap; gap: 12px; }
button { margin: 0; font: inherit; }
.secondary { color: #173753; background: #eaf2fa; }
.error { color: #a42020; }
@media (max-width: 450px) { .filter-grid { grid-template-columns: 1fr; } }
</style>
