<script setup>
import { onMounted } from 'vue';
import { createSeatQuery } from '../seatQuery.js';
const props = defineProps({ load: { type: Function, default: null }, receipt: { type: Object, default: null } });
const list = createSeatQuery(async () => {
  if (!props.load) throw new Error('我的预约接口尚未接入，暂时无法获取预约记录。');
  return props.load();
});
const state = list.state;
const labels = { RESERVED: '已预约', CHECKED_IN: '已签到', CANCELLED: '已取消', COMPLETED: '已完成', NO_SHOW: '未签到违约' };
onMounted(() => list.search({}));
</script>

<template>
  <section aria-labelledby="my-reservations-title" :aria-busy="state.loading">
    <h2 id="my-reservations-title">我的预约</h2>
    <p v-if="receipt" role="status">预约成功，预约编号：{{ receipt.id }}。</p>
    <p v-if="state.loading" role="status">正在获取预约记录…</p>
    <div v-else-if="state.error">
      <p role="alert">{{ state.error }}</p>
      <button type="button" @click="list.retry">重新获取</button>
    </div>
    <p v-else-if="state.seats?.length === 0">暂无预约记录。</p>
    <ul v-else>
      <li v-for="item in state.seats" :key="item.id">
        <strong>{{ item.buildingName }} {{ item.roomName }} · 座位 {{ item.seatNo || '编号待确认' }}</strong>
        <p>{{ item.startTime }} 至 {{ item.endTime }}</p>
        <p>{{ labels[item.status] || '状态待确认' }} · 预约编号 {{ item.id }}</p>
      </li>
    </ul>
  </section>
</template>

<style scoped>
h2 { margin-top: 0; font-size: 20px; }
ul { list-style: none; padding: 0; }
li { padding: 16px 0; border-bottom: 1px solid #dce5ee; overflow-wrap: anywhere; }
p { overflow-wrap: anywhere; }
</style>
