<script setup>
import {ref} from 'vue';
import PageState from '../components/PageState.vue';

const viewState=ref('normal');
const failure=ref(null);
</script>

<template>
 <header><h1>我的报修</h1><p>查看当前用户提交的报修工单。</p></header>
 <PageState :state="viewState" :failure="failure" empty-text="当前没有报修工单">
  <p>工单列表将在 TASK-M3-FE-03 接入。</p>
 </PageState>
</template>
