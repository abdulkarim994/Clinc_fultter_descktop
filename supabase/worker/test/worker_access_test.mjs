// Isolated R2 request matrix. Identity succeeds, live session scope can change.
import assert from 'node:assert/strict';
import worker from '../dental-xray-worker.js';

const actor='aaaaaaaa-0000-4000-8000-000000000001';
const tenant='bbbbbbbb-0000-4000-8000-000000000002';
const env={SUPABASE_URL:'https://synthetic.invalid',SUPABASE_ANON_KEY:'test'};
let decision={read:true,write:true,tenant_id:tenant,actor};
let storageCalls=0, checks=0, requests=0;
globalThis.fetch=async url=>{
  if(url.endsWith('/auth/v1/user'))return Response.json({id:actor});
  if(url.endsWith('/rpc/xray_access_v1')){
    checks++;
    if(decision===null)throw Error('offline');
    return Response.json(decision);
  }
  if(url.endsWith('/rpc/storage_can_upload'))return Response.json({allowed:true});
  throw Error('Unexpected request');
};
env.XRAY_BUCKET={
  get:async()=>{storageCalls++;return {body:'image',httpMetadata:{}}},
  head:async()=>{storageCalls++;return {size:5}},
  list:async()=>{storageCalls++;return {objects:[]}},
  put:async()=>{storageCalls++},
  delete:async()=>{storageCalls++},
};
const key='/image/'+encodeURIComponent(tenant+'/full/test/file.jpg');
const reads=[['GET',key],['HEAD',key],['GET',key+'?v=thumb'],['GET','/list/test']];
const writes=[['POST','/upload'],['POST','/upload?v=thumb'],['DELETE',key]];
const token='test.'+Buffer.from(JSON.stringify({exp:Math.floor(Date.now()/1000)+300})).toString('base64url')+'.test';
async function run(routes,expected){
  for(const [method,path] of routes) {
    const before=storageCalls;
    const result=await worker.fetch(new Request('https://worker.invalid'+path,{
      method,headers:{Authorization:'Bearer '+token},
      body:method==='POST'?new Uint8Array(8):undefined,
    }),env);
    requests++;
    assert.equal(result.status,expected,method+' '+path);
    if(expected!==200)assert.equal(storageCalls,before,'denied before touching storage');
    else assert.ok(storageCalls>before,'access reached isolated storage');
  }
}
await run(reads,200);
decision.write=false;
await run(reads,200);
await run(writes,403);
decision={read:false,write:false};
await run([...reads,...writes],403);
decision={read:true,write:true,tenant_id:tenant,actor:tenant};
await run(reads,403);
decision=null;
await run([...reads,...writes],503);
assert.equal(requests,checks,'each request needs a new authorization decision');
console.log('PASS',requests,'image access checks');
