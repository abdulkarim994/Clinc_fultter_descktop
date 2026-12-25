// م363 — حرّاسُ عاملِ الأشعة (W-01 مصادقةٌ حقيقية · W-02 منعٌ عند الفشل)
//
// يُشغَّل بلا تبعيات:  node supabase/worker/test/worker_auth_test.mjs
//
// 🔴 شاهدٌ سالبٌ مقصود: هذه الحالاتُ **تسقط** على النسخة القديمة التي تفكّ
// base64 وتسمح عند فشل فحص الحصة — فهي تحرس القرارَ لا تصفه.

import worker from "../dental-xray-worker.js";

const OWNER = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";

const b64u = (o) =>
  Buffer.from(JSON.stringify(o)).toString("base64").replace(/=+$/, "");

/**
 * رمزٌ مزيَّفٌ بثلاثة أجزاء — بنيةٌ صحيحةٌ وتوقيعٌ لا معنى له.
 *
 * 🔴 كلُّ نداءٍ يولّد رمزاً **فريداً** (jti عشوائيّ) بقصد: العاملُ يخبّئ
 * الرموزَ الصحيحةَ ستين ثانية، فرمزٌ مشتركٌ بين حالتَي اختبارٍ يجعل الحالةَ
 * الثانية تقرأ من الذاكرة فلا تختبر شيئاً. (وهذا التخبئةُ مقصودةٌ في
 * الإنتاج: معرضُ صورٍ لا يدفع نداءَ تحقّقٍ لكلِّ صورة، وثمنُها أنّ إبطالَ
 * رمزٍ يسري بعد دقيقةٍ على الأكثر.)
 */
let _jti = 0;
const forged = (sub, extra = {}) =>
  `${b64u({ alg: "HS256", typ: "JWT" })}.${b64u({ sub, exp: Math.floor(Date.now() / 1000) + 3600, jti: `t${++_jti}`, ...extra })}.ZmFrZQ`;

const expired = (sub) =>
  `${b64u({ alg: "HS256", typ: "JWT" })}.${b64u({ sub, exp: Math.floor(Date.now() / 1000) - 60 })}.ZmFrZQ`;

let failures = 0;
let checks = 0;
function ok(cond, label) {
  checks++;
  if (!cond) {
    failures++;
    console.log(`  ❌ ${label}`);
  } else {
    console.log(`  ✅ ${label}`);
  }
}

/** بيئةٌ وهمية: `authValid` أسماءُ الرموز التي يعترف بها Supabase. */
function makeEnv({
  authOutcome = "ok", // ok | invalid | down | garbage
  authUserId = OWNER,
  quotaOutcome = "allow", // allow | deny | down | http500 | garbage
  objects = {},
  configured = true,
} = {}) {
  const put = [];
  const del = [];
  const env = {
    SUPABASE_URL: configured ? "https://example.supabase.co" : undefined,
    SUPABASE_ANON_KEY: configured ? "anon-key" : undefined,
    XRAY_BUCKET: {
      async put(key, body, opts) {
        put.push({ key, size: body.byteLength ?? body.length, opts });
      },
      async get(key) {
        return objects[key] ? { body: objects[key], httpMetadata: {} } : null;
      },
      async head(key) {
        return objects[key] ? { size: objects[key].length } : null;
      },
      async delete(key) {
        del.push(key);
      },
      async list({ prefix }) {
        return {
          objects: Object.keys(objects)
            .filter((k) => k.startsWith(prefix))
            .map((k) => ({ key: k, size: objects[k].length, customMetadata: {} })),
        };
      },
    },
    _put: put,
    _del: del,
  };

  globalThis.fetch = async (u, init) => {
    const s = String(u);
    if (s.endsWith("/auth/v1/user")) {
      if (authOutcome === "down") throw new Error("network");
      if (authOutcome === "invalid") return new Response("{}", { status: 401 });
      if (authOutcome === "garbage") return new Response("not json", { status: 200 });
      return new Response(JSON.stringify({ id: authUserId }), { status: 200 });
    }
    // The deployed authorization path now resolves the verified owner's
    // tenant with this membership RPC before quota/object access.
    if (s.endsWith("/rpc/my_membership")) {
      return Response.json({ is_owner: true, active: true, tenant_id: authUserId });
    }
    if (s.endsWith("/rpc/storage_can_upload")) {
      if (quotaOutcome === "down") throw new Error("network");
      if (quotaOutcome === "http500") return new Response("boom", { status: 500 });
      if (quotaOutcome === "garbage") return new Response("{}", { status: 200 });
      const allowed = quotaOutcome === "allow";
      return new Response(
        JSON.stringify({ enforced: true, allowed, used: 10, quota: 10 }),
        { status: 200 },
      );
    }
    throw new Error(`نداءٌ غيرُ متوقَّع: ${s}`);
  };
  return env;
}

const W = "https://w.example.dev";
const call = (env, path, init = {}) =>
  worker.fetch(new Request(`${W}${path}`, init), env);

const bearer = (t) => ({ Authorization: `Bearer ${t}` });

console.log("م363/أ — 🔴 W-01: الرمزُ المزيَّفُ لا يمرّ إلى المخزن");
{
  // Supabase يرفض الرمزَ المزيَّف ⇒ 401 على كلِّ المسارات، وصفرُ لمسٍ للمخزن.
  const env = makeEnv({ authOutcome: "invalid", objects: { [`${OWNER}/p/1.jpg`]: "IMG" } });
  const t = forged(OWNER);
  const r1 = await call(env, `/image/${encodeURIComponent(`${OWNER}/p/1.jpg`)}`, { headers: bearer(t) });
  ok(r1.status === 401, `قراءةُ صورةٍ برمزٍ مزيَّف ⇒ 401 (كان: ${r1.status})`);
  const r2 = await call(env, "/list/p", { headers: bearer(t) });
  ok(r2.status === 401, `سردٌ برمزٍ مزيَّف ⇒ 401 (كان: ${r2.status})`);
  const r3 = await call(env, `/image/${encodeURIComponent(`${OWNER}/p/1.jpg`)}`, { method: "DELETE", headers: bearer(t) });
  ok(r3.status === 401, `حذفٌ برمزٍ مزيَّف ⇒ 401 (كان: ${r3.status})`);
  const r4 = await call(env, "/upload", { method: "POST", headers: bearer(t), body: new Uint8Array(16) });
  ok(r4.status === 401, `رفعٌ برمزٍ مزيَّف ⇒ 401 (كان: ${r4.status})`);
  ok(env._put.length === 0, "🔴 لا ملفَّ كُتب برمزٍ مزيَّف");
  ok(env._del.length === 0, "🔴 لا ملفَّ حُذف برمزٍ مزيَّف");
}

console.log("م363/ب — الجلسةُ الصحيحةُ تصل إلى ملفها وحدَه");
{
  const env = makeEnv({
    authUserId: OWNER,
    objects: { [`${OWNER}/p/1.jpg`]: "IMG", [`${OTHER}/p/9.jpg`]: "OTHER" },
  });
  const t = forged(OWNER); // التوقيعُ لا يهمّ: Supabase الوهميُّ يعترف
  const mine = await call(env, `/image/${encodeURIComponent(`${OWNER}/p/1.jpg`)}`, { headers: bearer(t) });
  ok(mine.status === 200, `صاحبُ الملف يقرأ ملفَه ⇒ 200 (كان: ${mine.status})`);
  ok(mine.headers.get("Cache-Control")?.startsWith("private"), "التخزينُ المؤقّتُ private لا public");
  const theirs = await call(env, `/image/${encodeURIComponent(`${OTHER}/p/9.jpg`)}`, { headers: bearer(t) });
  ok(theirs.status === 403, `ملفُّ غيرِه ⇒ 403 (كان: ${theirs.status})`);
  const delTheirs = await call(env, `/image/${encodeURIComponent(`${OTHER}/p/9.jpg`)}`, { method: "DELETE", headers: bearer(t) });
  ok(delTheirs.status === 403 && env._del.length === 0, "لا يحذف ملفَّ غيرِه");
  const lst = await call(env, "/list/p", { headers: bearer(t) });
  const body = await lst.json();
  ok(lst.status === 200 && body.items.length === 1 && body.items[0].key.startsWith(OWNER + "/"),
    "السردُ محصورٌ بنطاقه");
}

console.log("م363/ج — 🔴 الهويةُ من نتيجة التحقّق لا من الحمولة");
{
  // الحمولةُ تدّعي OTHER بينما Supabase يقول OWNER ⇒ النطاقُ نطاقُ OWNER.
  const env = makeEnv({ authUserId: OWNER, objects: { [`${OTHER}/p/9.jpg`]: "OTHER" } });
  const t = forged(OTHER);
  const r = await call(env, `/image/${encodeURIComponent(`${OTHER}/p/9.jpg`)}`, { headers: bearer(t) });
  ok(r.status === 403, `ادّعاءُ sub لحسابٍ آخر لا يمنح نطاقَه (كان: ${r.status})`);
}

console.log("م363/د — الرمزُ المنتهي والمعطوب والغائب");
{
  const env = makeEnv();
  const r1 = await call(env, "/list/p", { headers: bearer(expired(OWNER)) });
  ok(r1.status === 401, `منتهي الصلاحية ⇒ 401 (كان: ${r1.status})`);
  const r2 = await call(env, "/list/p", { headers: bearer("abc") });
  ok(r2.status === 401, `رمزٌ بلا ثلاثة أجزاء ⇒ 401 (كان: ${r2.status})`);
  const r3 = await call(env, "/list/p");
  ok(r3.status === 401, `بلا رمزٍ إطلاقاً ⇒ 401 (كان: ${r3.status})`);
}

console.log("م363/هـ — 🔴 تعذُّرُ خدمة التحقّق يمنع ولا يسمح");
{
  for (const outcome of ["down", "garbage"]) {
    const env = makeEnv({ authOutcome: outcome });
    const r = await call(env, "/upload", { method: "POST", headers: bearer(forged(OWNER)), body: new Uint8Array(8) });
    ok(r.status === 503, `خدمةُ التحقّق «${outcome}» ⇒ 503 (كان: ${r.status})`);
    ok(env._put.length === 0, `🔴 لا رفعَ عند «${outcome}»`);
  }
  const env = makeEnv({ configured: false });
  const r = await call(env, "/list/p", { headers: bearer(forged(OWNER)) });
  ok(r.status === 503, `ربطٌ غائب ⇒ 503 لا سماحٌ ضمنيّ (كان: ${r.status})`);
}

console.log("م363/و — 🔴 W-02: بوابةُ الحصة مانعةٌ عند الفشل");
{
  const deny = makeEnv({ quotaOutcome: "deny" });
  const r0 = await call(deny, "/upload", { method: "POST", headers: bearer(forged(OWNER)), body: new Uint8Array(128) });
  ok(r0.status === 413 && deny._put.length === 0, `رفضٌ صريحٌ للحصة ⇒ 413 بلا كتابة (كان: ${r0.status})`);

  for (const outcome of ["down", "http500", "garbage"]) {
    const env = makeEnv({ quotaOutcome: outcome });
    const r = await call(env, "/upload", { method: "POST", headers: bearer(forged(OWNER)), body: new Uint8Array(128) });
    ok(r.status === 503, `فحصُ الحصة «${outcome}» ⇒ 503 (كان: ${r.status})`);
    ok(env._put.length === 0, `🔴 لا ملفَّ كُتب عند «${outcome}» (السلوكُ القديم كان يكتب)`);
  }

  const allow = makeEnv({ quotaOutcome: "allow" });
  const rOk = await call(allow, "/upload", { method: "POST", headers: bearer(forged(OWNER)), body: new Uint8Array(64) });
  ok(rOk.status === 200 && allow._put.length === 1, "المسارُ الشرعيُّ يرفع كما كان");
  ok(allow._put[0].key.startsWith(OWNER + "/"), "المفتاحُ مشتقٌّ خادمياً في نطاق المالك");
}

console.log("م363/ز — تنقيةُ مقاطع المفتاح");
{
  const env = makeEnv();
  await call(env, "/upload", {
    method: "POST",
    headers: { ...bearer(forged(OWNER)), "X-Patient-Name": "../../etc/passwd", "X-File-Name": "a/b?c.jpg" },
    body: new Uint8Array(8),
  });
  const key = env._put[0].key;
  ok(key.startsWith(OWNER + "/full/") && !key.includes("..") && key.split("/").length === 4,
    `مقاطعٌ منقّاةٌ (المفتاح: ${key.replace(OWNER, "UID")})`);
}

console.log("م363/ح — حدُّ الحجم");
{
  const env = makeEnv();
  const r = await call(env, "/upload", {
    method: "POST",
    headers: { ...bearer(forged(OWNER)), "Content-Length": String(6 * 1024 * 1024) },
    body: new Uint8Array(16),
  });
  ok(r.status === 413 && env._put.length === 0, `Content-Length فوق الحد ⇒ 413 قبل القراءة (كان: ${r.status})`);
}

console.log(`\nالنتيجة: ${checks - failures}/${checks} ناجح`);
if (failures) {
  console.log(`❌ ${failures} ساقط`);
  process.exit(1);
}
console.log("✅ كلُّ الحرّاس خضراء");
