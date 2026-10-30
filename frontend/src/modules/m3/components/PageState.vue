<script setup>
defineProps({
 state:{type:String,default:'normal',validator:value=>['loading','empty','error','normal'].includes(value)},
 failure:{type:Object,default:null},
 loadingText:{type:String,default:'正在加载...'},
 emptyText:{type:String,default:'暂无数据'}
});
defineEmits(['recover']);
</script>

<template>
 <section class="page-state" :data-state="state" :aria-busy="state==='loading'">
  <div v-if="state==='loading'" class="page-state__panel" role="status" aria-live="polite">
   <span class="page-state__spinner" aria-hidden="true"/>
   <p>{{loadingText}}</p>
  </div>
  <div v-else-if="state==='error'" class="page-state__panel" role="alert">
   <h2>{{failure?.title||'请求失败'}}</h2>
   <p>{{failure?.message||'请稍后重试。'}}</p>
   <button v-if="failure?.recoveryLabel" type="button" @click="$emit('recover',failure.recovery)">
    {{failure.recoveryLabel}}
   </button>
  </div>
  <div v-else-if="state==='empty'" class="page-state__panel" role="status">
   <p>{{emptyText}}</p>
   <slot name="actions"/>
  </div>
  <div v-else class="page-state__content">
   <slot/>
   <slot name="actions"/>
  </div>
 </section>
</template>

<style scoped>
.page-state{min-height:180px}
.page-state__panel{display:grid;place-items:center;align-content:center;gap:10px;min-height:180px;text-align:center}
.page-state__panel h2,.page-state__panel p{margin:0}
.page-state__content{display:grid;gap:16px}
.page-state__spinner{width:28px;height:28px;border:3px solid #c9d7e4;border-top-color:#176da3;border-radius:50%;animation:page-state-spin .8s linear infinite}
@keyframes page-state-spin{to{transform:rotate(360deg)}}
@media(prefers-reduced-motion:reduce){.page-state__spinner{animation:none}}
</style>
