<script setup>
import {ref} from 'vue';
import PageState from '../components/PageState.vue';

const viewState=ref('normal');
const failure=ref(null);
</script>

<template>
 <header><h1>创建报修</h1><p>填写位置和故障信息，创建新的物业工单。</p></header>
 <PageState :state="viewState" :failure="failure" empty-text="还没有可用的报修信息">
  <p>报修表单将在 TASK-M3-FE-02 接入。</p>
 </PageState>
</template>
