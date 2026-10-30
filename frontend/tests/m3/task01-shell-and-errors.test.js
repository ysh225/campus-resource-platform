import {test} from 'node:test';
import assert from 'node:assert/strict';

import {
 M3_ERROR_KIND,
 M3_RECOVERY,
 normalizeM3Error,
 presentM3Failure
} from '../../src/modules/m3/errors/m3ErrorPolicy.js';
import {request} from '../../src/shared/api.js';

test('HTTP failures map to one M3 error kind per status',()=>{
 const cases=[
  [401,M3_ERROR_KIND.LOGIN_REQUIRED,M3_RECOVERY.SIGN_IN],
  [403,M3_ERROR_KIND.FORBIDDEN,M3_RECOVERY.NONE],
  [404,M3_ERROR_KIND.NOT_FOUND,M3_RECOVERY.GO_BACK],
  [409,M3_ERROR_KIND.CONFLICT,M3_RECOVERY.REFRESH_RESOURCE],
  [503,M3_ERROR_KIND.UNAVAILABLE,M3_RECOVERY.RETRY]
 ];

 for(const [status,kind,recovery] of cases){
  const failure=normalizeM3Error({kind:'http',status,message:`HTTP ${status}`});
  assert.equal(failure.kind,kind);
  assert.equal(failure.recovery,recovery);
 }
});

test('network failures use the shared network recovery policy',()=>{
 const failure=normalizeM3Error({kind:'network',message:'offline'});
 assert.equal(failure.kind,M3_ERROR_KIND.NETWORK);
 assert.equal(failure.recovery,M3_RECOVERY.CHECK_THEN_RETRY);
 assert.equal(failure.retryable,true);
});

test('unknown failures do not infer HTTP status from message text',()=>{
 const failure=normalizeM3Error(new Error('403 Forbidden'));
 assert.equal(failure.kind,M3_ERROR_KIND.UNKNOWN);
 assert.equal(failure.recovery,M3_RECOVERY.NONE);
});

test('presentation exposes a stable title, message, and recovery label',()=>{
 const failure=normalizeM3Error({kind:'http',status:409,message:'请刷新'});
 const presentation=presentM3Failure(failure);
 assert.equal(presentation.title,'工单状态已变化');
 assert.equal(presentation.message,'请刷新');
 assert.equal(presentation.recovery,M3_RECOVERY.REFRESH_RESOURCE);
 assert.equal(presentation.recoveryLabel,'刷新状态');
});

test('shared request failures enter the M3 error entry with their HTTP status',async()=>{
 globalThis.sessionStorage={getItem:()=> 'test-token'};
 globalThis.fetch=async()=>({
  ok:false,
  status:503,
  json:async()=>({code:'SERVICE_UNAVAILABLE',message:'服务维护中'})
 });

 let failure;
 try{
  await request('/api/m3/tickets');
 }catch(error){
  failure=normalizeM3Error(error);
 }

 assert.equal(failure.kind,M3_ERROR_KIND.UNAVAILABLE);
 assert.equal(failure.recovery,M3_RECOVERY.RETRY);
 assert.equal(failure.message,'服务维护中');
});
