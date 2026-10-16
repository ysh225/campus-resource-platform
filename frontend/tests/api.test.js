import {test} from 'node:test'; import assert from 'node:assert/strict';
import {request} from '../src/shared/api.js';
test('request sends bearer token and unwraps response',async()=>{
 globalThis.sessionStorage={getItem:()=> 'test-token'};
 globalThis.fetch=async(path,options)=>{assert.equal(path,'/api/m1/ping');assert.equal(options.headers.Authorization,'Bearer test-token');return {ok:true,json:async()=>({data:{service:'m1-service'}})};};
 assert.deepEqual(await request('/api/m1/ping'),{service:'m1-service'});
});
test('401 clears expired token and exposes server message',async()=>{
 let cleared=false;globalThis.sessionStorage={getItem:()=> 'expired',removeItem:()=>{cleared=true;}};
 globalThis.fetch=async()=>({ok:false,status:401,json:async()=>({message:'请登录'})});
 await assert.rejects(request('/api/platform/auth/me'),/请登录/);assert.equal(cleared,true);
});
