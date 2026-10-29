<script setup>
defineProps({ view: String, eligibility: Object });
</script>

<template>
  <section class="m2-card m2-empty">
    <span class="m2-empty-symbol" aria-hidden="true">{{ view === 'approval' ? '◎' : view === 'space' ? '▦' : '▤' }}</span>
    <span class="m2-tag">等待后端接口</span>
    <h2>{{ view === 'approval' ? '审批中心暂未开放' : view === 'space' ? '空间管理暂未开放' : '申请记录暂未开放' }}</h2>
    <p v-if="view === 'approval'">后端尚未交付待办、已办、通过及驳回接口。<br>现阶段可以在申请前预览审批流程。</p>
    <p v-else-if="view === 'space'">楼栋、教室、座位、插座及开放时间的管理接口尚未交付。<br>目前可在“教室查询”查看有权限访问的教室与周开放时间。</p>
    <p v-else>申请列表、实时详情、撤销与历史查询接口尚未交付。<br>当前标签页最近一次提交结果请查看“提交回执”。</p>
    <div v-if="view === 'approval' && eligibility" class="m2-approval-scope"><strong>当前账号审批资格</strong><p>{{ eligibility.canApprove ? '具备基础审批权限' : '不具备审批权限或未配置审批范围' }}</p><p v-if="eligibility.canApprove">院系范围：{{ eligibility.approvalDepartmentIds.join('、') }}。实际待办仍需后端校验指定审批人与当前环节。</p></div>
  </section>
</template>
