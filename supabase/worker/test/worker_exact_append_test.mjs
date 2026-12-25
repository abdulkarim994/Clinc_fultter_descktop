import assert from "node:assert/strict";
import { createHash, webcrypto } from "node:crypto";
import worker from "../dental-xray-worker.js";
globalThis.crypto ??= webcrypto;
const owner = "11111111-1111-4111-8111-111111111111";
const member = "22222222-2222-4222-8222-222222222222";
const hash = bytes => createHash("sha256").update(bytes).digest("hex");
const full = new Uint8Array([1, 2, 3, 4]);
const thumbnail = new Uint8Array([8, 9]);
const filename = `qa-exact-v1-synthetic-op-12345-${hash(full)}.jpg`;
const ref = "0123456789abcdef";
const fullKey = `${owner}/full/${ref}/${filename}`;
const thumbKey = `${owner}/thumb/${ref}/${filename}`;
let serial = 0;
let actor = owner;
const token = () => {
  const encode = o => Buffer.from(JSON.stringify(o)).toString("base64url");
  return `${encode({alg:"HS256"})}.${encode({sub:actor,exp:Math.floor(Date.now()/1000)+3600,jti:++serial})}.test`;
};
let quotaAllowed = true;
globalThis.fetch = async url => {
  const path = String(url);
  if (path.endsWith("/auth/v1/user")) return Response.json({id:actor});
  if (path.endsWith("/rpc/my_membership")) {
    return Response.json({is_owner:actor===owner,tenant_id:owner,active:true});
  }
  if (path.endsWith("/rpc/storage_can_upload")) {
    return Response.json({allowed:quotaAllowed,enforced:true});
  }
  throw new Error("unexpected synthetic service");
};
const objects = new Map();
let writes = 0;
const env = {
  SUPABASE_URL:"https://synthetic.invalid",SUPABASE_ANON_KEY:"synthetic",
  QA_EXACT_XRAY_APPEND:"1",QA_EXACT_XRAY_OWNER:owner,
  XRAY_BUCKET:{
    async put(key, body, options) {
      assert.equal(options.onlyIf?.get("If-None-Match"), "*");
      if (objects.has(key)) return null;
      const bytes = new Uint8Array(body);
      assert.equal(Buffer.from(options.sha256).toString("hex"),hash(bytes));
      const row = {size:bytes.length, bytes, customMetadata:options.customMetadata};
      objects.set(key,row); writes++;
      return row;
    },
    async head(key) {return objects.get(key)??null;},
  }
};
async function call(path, {method="GET",body,tenant=owner, name=filename}={}) {
  return worker.fetch(new Request(`https://synthetic.invalid${path}`,{
    method,body,headers:{Authorization:`Bearer ${token()}`,
      "X-Tenant-Id":tenant,"X-Patient-Name":ref,"X-File-Name":name}
  }),env);
}
const route = "/qa-exact-append/v1";
env.QA_EXACT_XRAY_APPEND = "0";
assert.equal((await call(route)).status,403);
assert.equal((await call(route,{method:"PUT",body:full})).status,403);
env.QA_EXACT_XRAY_APPEND = "1";
env.QA_EXACT_XRAY_OWNER = member;
assert.equal((await call(route,{method:"PUT",body:full})).status,403);
env.QA_EXACT_XRAY_OWNER = owner;
actor=member;
assert.equal((await call(route,{method:"PUT",body:full})).status,403);
actor=owner;
assert.equal((await call(route,{method:"PUT",body:full,tenant:member})).status,403);
assert.equal(writes,0);
assert.deepEqual(await (await call(route)).json(),{protocol:1,conditional_create:true});
quotaAllowed=false;
assert.equal((await call(route,{method:"PUT",body:full})).status,413);
quotaAllowed=true;
assert.equal((await call(route,{method:"PUT",body:new Uint8Array([7])})).status,400);
assert.equal(writes,0);
const put = await call(route,{method:"PUT",body:full});
assert.equal(put.status,200);
const receipt=await put.json();
assert.equal(receipt.protocol,1);
assert.equal(receipt.key,fullKey);
assert.equal(receipt.sha256,hash(full));
assert.equal(receipt.size,full.length);
assert.equal(receipt.variant,"full");
assert.equal((await call(route,{method:"PUT",body:full})).status,412);
assert.equal(writes,1);
const head=await call("/image/"+encodeURIComponent(fullKey),{method:"HEAD"});
assert.equal(head.status,200);
assert.equal(head.headers.get("X-Content-SHA256"),hash(full));
const thumb=await call(route+"?v=thumb",{method:"PUT",body:thumbnail});
assert.equal(thumb.status,200);
assert.equal((await thumb.json()).key,thumbKey);
assert.equal((await call(route+"?v=thumb",{method:"PUT",body:new Uint8Array([0,0])})).status,412);
assert.equal(hash(objects.get(thumbKey).bytes),hash(thumbnail));
const thumbHead=await call("/image/"+encodeURIComponent(fullKey)+"?v=thumb",{method:"HEAD"});
assert.equal(thumbHead.headers.get("X-Content-SHA256"),hash(thumbnail));
// The existing legacy upload and explicit image PUT cannot overwrite the
// reserved exact key, even for the owner of the bucket.
assert.equal((await call("/upload",{method:"PUT",body:full})).status,403);
assert.equal((await call("/image/"+encodeURIComponent(fullKey),{method:"PUT",body:full})).status,403);
assert.equal(writes,2);
assert.equal(objects.size,2);
console.log("PASS exact conditional append: owner, tenant, disabled flag, quota, digest, duplicate/conflict, original+thumbnail HEAD, no legacy overwrite.");
