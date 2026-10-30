<script setup>
import {ref} from 'vue';
import PageState from '../components/PageState.vue';

const viewState=ref('normal');
const failure=ref(null);
</script>

<template>
 <header><h1>工单详情</h1><p>查看工单状态、处理信息和时间线。</p></header>
 <PageState :state="viewState" :failure="failure" empty-text="没有可显示的处理记录">
  <p>工单详情将在 TASK-M3-FE-04 接入。</p>
 </PageState>
</template>
