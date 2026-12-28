import assert from 'node:assert/strict';
import {webcrypto} from 'node:crypto';
import worker from '../dental-xray-worker.js';
globalThis.crypto ??= webcrypto;
const uid='aaaaaaaa-0000-4000-8000-000000000001';
let count=0;
for (const [guard,status] of [
  [{allowed:false,reason:'xray_disabled',enforced:false},403],
  [{allowed:false,reason:'xray_disabled',enforced:true},403],
  [{allowed:false,enforced:true,used:11,quota:10},413],
  [{allowed:false,enforced:false},403],
  [{allowed:true,enforced:false,would_block:true},200],
  [{allowed:true,enforced:true},200],
  [{enforced:true},503],
]) {
  const b64=o=>Buffer.from(JSON.stringify(o)).toString('base64url');
  const token=b64({alg:'HS256'})+'.'+b64({sub:uid,jti:++count,exp:Math.floor(Date.now()/1000)+3600})+'.fake';
  const writes=[];
  globalThis.fetch=async url=>{
    if(String(url).endsWith('/auth/v1/user'))return Response.json({id:uid});
    if(String(url).endsWith('/rpc/xray_access_v1'))return Response.json({tenant_id:uid,actor:uid,read:true,write:true});
    if(String(url).endsWith('/rpc/storage_can_upload'))return Response.json(guard);
    throw Error('unexpected request');
  };
  const env={SUPABASE_URL:'https://synthetic.invalid',SUPABASE_ANON_KEY:'synthetic',XRAY_BUCKET:{put:async key=>writes.push(key)}};
  const response=await worker.fetch(new Request('https://worker.invalid/upload',{method:'POST',headers:{Authorization:'Bearer '+token},body:new Uint8Array(8)}),env);
  assert.equal(response.status,status,JSON.stringify(guard));
  assert.equal(writes.length,status===200?1:0,'denials must not write to R2');
}
console.log(`PASS: ${count} worker quota/feature scenarios.`);
