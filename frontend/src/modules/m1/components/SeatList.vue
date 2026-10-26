<script setup>
// M1-FE-01：沿用接口草案字段；null 表示尚未查询，[] 表示查询无结果。
defineProps({
  seats: { type: Array, default: null },
  loading: { type: Boolean, default: false },
  error: { type: String, default: '' },
  selectionDisabled: { type: Boolean, default: false }
});
defineEmits(['retry', 'select']);
function availability(seat) {
  if (seat.available === true) return { text: '可预约', tone: 'available' };
  if (seat.available === false) return { text: '不可预约', tone: 'unavailable' };
  return { text: '状态待确认', tone: 'unknown' };
}
function socketLabel(value) {
  if (value === true) return '带插座';
  if (value === false) return '无插座';
  return '插座信息待确认';
}
</script>

<template>
  <section aria-labelledby="m1-seat-list-title" :aria-busy="loading">
    <div class="list-heading">
      <h2 id="m1-seat-list-title">座位列表</h2>
      <span v-if="!loading && !error && seats !== null" class="muted">当前列表 {{ seats.length }} 个座位</span>
    </div>
    <p v-if="loading" class="empty" role="status">正在查询座位，请稍候…</p>
    <div v-else-if="error" class="query-error">
      <p role="alert">{{ error }}</p>
      <button type="button" @click="$emit('retry')">按原条件重试</button>
    </div>
    <p v-else-if="seats === null" class="empty" role="status">请选择筛选条件后查询座位。</p>
    <p v-else-if="seats.length === 0" class="empty" role="status">没有符合条件的座位，请调整筛选条件。</p>
    <ul v-else class="seat-grid" aria-label="座位查询结果">
      <li v-for="seat in seats" :key="seat.seatId" class="seat-card">
        <div class="seat-heading">
          <h3>座位 {{ seat.seatNo || '编号待确认' }}</h3>
          <span class="badge" :class="availability(seat).tone">{{ availability(seat).text }}</span>
        </div>
        <p v-if="seat.roomName" class="room">{{ seat.roomName }}</p>
        <p class="socket" :class="{ 'with-socket': seat.hasSocket === true }">
          <span aria-hidden="true">{{ seat.hasSocket === true ? '⚡' : '·' }}</span>
          {{ socketLabel(seat.hasSocket) }}
        </p>
        <p v-if="seat.available === false && seat.unavailableReason" class="reason">不可用原因：{{ seat.unavailableReason }}</p>
        <button type="button" :disabled="selectionDisabled || seat.available !== true || !seat.seatId"
          :aria-label="`预约座位 ${seat.seatNo || ''}`" @click="$emit('select', seat)">选择并预约</button>
      </li>
    </ul>
    <p v-if="!loading && !error && seats && seats.length" class="muted">可用状态以所查询时段为准，提交预约时仍需由服务端确认。</p>
  </section>
</template>

<style scoped>
h2 { margin: 0; font-size: 20px; }
.list-heading, .seat-heading { display: flex; align-items: center; justify-content: space-between; flex-wrap: wrap; gap: 8px; }
.muted, .room, .reason { color: #526477; font-size: 14px; }
.empty { padding: 24px 12px; text-align: center; color: #526477; background: #f4f6fa; border-radius: 8px; }
.query-error { padding: 16px; background: #fff2ee; border-radius: 8px; color: #87391f; }
.query-error button { margin: 0; }
.query-error button:focus-visible { outline: 3px solid #176da3; outline-offset: 3px; }
.seat-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(220px, 1fr)); list-style: none; padding: 0; gap: 16px; }
.seat-card { min-width: 0; padding: 16px; border: 1px solid #dce5ee; border-radius: 8px; overflow-wrap: anywhere; }
h3 { margin: 0; font-size: 17px; }
.badge { padding: 3px 10px; border-radius: 16px; font-size: 13px; }
.available { color: #17603b; background: #e6f4eb; }
.unavailable { color: #87391f; background: #fff0e7; }
.unknown { color: #526477; background: #edf0f4; }
.socket { margin: 10px 0 0; font-size: 14px; }
.with-socket { color: #155a88; font-weight: 600; }
.room, .reason { margin-bottom: 0; }
@media (max-width: 450px) { .seat-grid { grid-template-columns: 1fr; } }
</style>
