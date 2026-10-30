<script setup>
import {ref} from 'vue';
import PageState from '../components/PageState.vue';

const viewState=ref('normal');
const failure=ref(null);
</script>

<template>
 <header><h1>工单管理</h1><p>查看物业工单并进入派单流程。</p></header>
 <PageState :state="viewState" :failure="failure" empty-text="当前没有待处理的工单">
  <p>物业管理列表将在 TASK-M3-FE-05 和 TASK-M3-FE-06 接入。</p>
 </PageState>
</template>
