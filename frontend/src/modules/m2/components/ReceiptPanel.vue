<script setup>
import { formatTime, statusLabels } from '../domain.js';
defineProps({ receipt: Object, canStart: Boolean });
const emit = defineEmits(['new']);
</script>

<template>
  <section v-if="!receipt" class="m2-card m2-empty"><span class="m2-empty-symbol" aria-hidden="true">▤</span><h2>当前标签页暂无提交回执</h2><p>提交成功后，可在这里查看最近一份申请的创建回执。<br>完整申请记录及实时进度查询等待后端接口接入。</p><button class="m2-button" :disabled="!canStart" @click="emit('new')">前往查询教室</button></section>
  <div v-else>
    <section class="m2-card">
      <div class="m2-section-heading"><div><span class="m2-eyebrow">SUBMISSION RECEIPT</span><h2>申请已提交</h2></div><span class="m2-tag m2-tag-green">创建回执</span></div>
      <div class="m2-alert">这是提交时的固定快照，不能用于确认当前审批结果。当前标签页仅保留此账号最近一份回执，关闭标签页后可能无法恢复。</div>
      <dl class="m2-receipt-grid">
        <div class="m2-span-all"><dt>申请编号</dt><dd class="m2-id">{{ receipt.applicationId }}</dd></div>
        <div><dt>教室</dt><dd>{{ receipt.room.name }} · {{ receipt.room.buildingName }}</dd></div>
        <div><dt>申请人 / 使用人数</dt><dd>{{ receipt.applicantName }} / {{ receipt.attendeeCount }} 人</dd></div>
        <div><dt>开始时间（北京时间）</dt><dd>{{ formatTime(receipt.startTime) }}</dd></div>
        <div><dt>结束时间（北京时间）</dt><dd>{{ formatTime(receipt.endTime) }}</dd></div>
        <div><dt>提交时状态</dt><dd>{{ statusLabels[receipt.status] || receipt.status }} · 第 {{ receipt.currentStep }} 级</dd></div>
        <div><dt>创建时间</dt><dd>{{ formatTime(receipt.createdAt) }}</dd></div>
        <div class="m2-span-all"><dt>总审批截止时间（提交时）</dt><dd>{{ formatTime(receipt.approvalDeadline) }}</dd></div>
        <div class="m2-span-all"><dt>使用用途</dt><dd class="m2-purpose">{{ receipt.purpose }}</dd></div>
      </dl>
      <h3>提交时审批流程 <span class="m2-tag">版本 {{ receipt.policy.version }}</span></h3>
      <ol class="m2-timeline"><li v-for="stage in receipt.stages" :key="stage.stepNumber"><span class="m2-step-number">{{ stage.stepNumber }}</span><div><strong>{{ stage.name }}</strong><span class="m2-tag">{{ statusLabels[stage.status] || stage.status }}</span><p>{{ stage.approverName }} · 截止：{{ formatTime(stage.deadline) }}</p></div></li></ol>
      <p class="m2-small m2-muted">回执中的待审批状态不会在本地自动推进；审批截止时间经过也不代表后端已执行超时撤销。</p>
      <button class="m2-button" :disabled="!canStart" @click="emit('new')">发起另一份申请</button>
    </section>
  </div>
</template>
