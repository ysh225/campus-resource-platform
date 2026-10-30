<script setup>
import {ref} from 'vue';
import PageState from '../components/PageState.vue';

const viewState=ref('normal');
const failure=ref(null);
</script>

<template>
 <header><h1>维修任务</h1><p>查看分配给当前维修人员的工单。</p></header>
 <PageState :state="viewState" :failure="failure" empty-text="当前没有维修任务">
  <p>维修工作台将在 TASK-M3-FE-07 接入。</p>
 </PageState>
</template>
