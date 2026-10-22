// dental-xray-worker — عاملُ Cloudflare لصور الأشعة (R2 bucket: XRAY_BUCKET)
//
// م10-هـ (2026-10-22) — دعمُ حسابات العيادات (عزل العيادات على الخادم)
//  • بعد التحقّق من الرمز (كما في م363 حرفياً) نسأل Supabase نفسَه
//    `rpc/my_membership` بالرمز ذاته: المالك ⇒ النطاقُ معرّفُه هو (السلوكُ القديم
//    حرفياً)؛ حسابُ عيادةٍ فعّال ⇒ النطاقُ معرّفُ المالك (tenant_id)؛ موقوف ⇒ 403.
//  • النطاقُ (tenantId) يحلّ محلَّ userId في كلِّ حارس بادئة وفي اشتقاق المفتاح،
//    فصورُ حساب العيادة تُخزَّن تحت مجلّد المالك، والمالكُ يرى صورَه كلَّها.
//  • ترويسةُ X-Tenant-Id من العميل **لا يُوثَق بها**: إن أُرسلت وخالفت النطاقَ
//    المتحقَّق منه ⇒ 403. الهويةُ من الخادم وحده.
//  • فشلُ سؤال العضوية ⇒ منعٌ 503 (لا سماحَ ضمنياً) — نفسُ مبدأ م363.
//  • النسخةُ السابقة محفوظةٌ في عمليات النشر (Deployments) ويمكن الرجوعُ إليها.
//
// ============================================================================
//  م363 — W-01/W-02 (بلا تغيير): تحقّقٌ حقيقيٌّ عبر /auth/v1/user، وبوابةُ حصةٍ
//  مانعةٌ عند الفشل، وحارسُ الملكية بالبادئة، ومفتاحٌ خادميٌّ حتميّ (م378).
// ============================================================================

/** يقبل `?token=` أيضاً (متحقَّقاً منه). اجعلها "0" لإلزام الترويسة وحدها. */
const ALLOW_QUERY_TOKEN_DEFAULT = true;

/** عمرُ ذاكرة الرموز الصحيحة (ثانية) — قصيرٌ كي يسري الإبطالُ سريعاً. */
const AUTH_CACHE_TTL_MS = 60_000;

/** أقصى عددِ مدخلاتٍ في الذاكرة (حمايةٌ من التضخّم في عاملٍ طويل العمر). */
const AUTH_CACHE_MAX = 500;

const authCache = new Map(); // بصمةُ الرمز → { userId, tenantId, until }

const json = (body, status, cors) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });

/** بصمةٌ ثابتةٌ للرمز — مفتاحُ ذاكرةٍ لا يُخزّن الرمزَ نفسَه. */
async function tokenFingerprint(token) {
  const buf = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(token),
  );
  return [...new Uint8Array(buf)]
    .slice(0, 16)
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

/** قراءةُ `exp` بلا ثقةٍ — لرفضِ المنتهي مبكراً فقط. */
function localExpSeconds(token) {
  try {
    const parts = token.split(".");
    if (parts.length !== 3) return null;
    const b64 = parts[1].replace(/-/g, "+").replace(/_/g, "/");
    const payload = JSON.parse(atob(b64.padEnd(Math.ceil(b64.length / 4) * 4, "=")));
    return typeof payload.exp === "number" ? payload.exp : null;
  } catch {
    return null;
  }
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * م10-هـ — نطاقُ التخزين للمستخدم المتحقَّق منه. يعيد:
 *   { ok: true, tenantId }
 *   { ok: false, status: 403, reason: "membership_revoked" }
 *   { ok: false, status: 503, reason }   تعذّرُ السؤال ⇒ **منع**
 */
async function resolveTenant(env, token, userId) {
  let res;
  try {
    res = await fetch(`${env.SUPABASE_URL}/rest/v1/rpc/my_membership`, {
      method: "POST",
      headers: {
        apikey: env.SUPABASE_ANON_KEY,
        Authorization: `Bearer ${token}`,
        "Content-Type": "application/json",
      },
      body: "{}",
    });
  } catch {
    return { ok: false, status: 503, reason: "membership_unavailable" };
  }
  if (res.status === 401 || res.status === 403) {
    return { ok: false, status: 401, reason: "invalid_token" };
  }
  if (!res.ok) {
    return { ok: false, status: 503, reason: `membership_status_${res.status}` };
  }
  let m;
  try {
    m = await res.json();
  } catch {
    return { ok: false, status: 503, reason: "membership_bad_response" };
  }
  if (!m || typeof m !== "object") {
    return { ok: false, status: 503, reason: "membership_bad_shape" };
  }
  if (m.error === "membership_revoked") {
    return { ok: false, status: 403, reason: "membership_revoked" };
  }
  if (m.error) {
    return { ok: false, status: 401, reason: String(m.error).slice(0, 40) };
  }
  if (m.is_owner === true) {
    // المالك: النطاقُ هو معرّفُه نفسُه (السلوكُ القديم حرفياً).
    return { ok: true, tenantId: userId };
  }
  if (m.active !== true) {
    return { ok: false, status: 403, reason: "membership_revoked" };
  }
  const t = typeof m.tenant_id === "string" ? m.tenant_id : "";
  if (!UUID_RE.test(t)) {
    return { ok: false, status: 503, reason: "membership_bad_tenant" };
  }
  return { ok: true, tenantId: t };
}

/**
 * التحقّقُ الموحَّد. يعيد:
 *   { ok: true,  userId, tenantId }
 *   { ok: false, status: 401|403|503, reason }
 */
async function verifyToken(env, token) {
  if (!token || token.split(".").length !== 3) {
    return { ok: false, status: 401, reason: "malformed_token" };
  }
  if (!env.SUPABASE_URL || !env.SUPABASE_ANON_KEY) {
    return { ok: false, status: 503, reason: "auth_not_configured" };
  }

  const exp = localExpSeconds(token);
  if (exp !== null && exp * 1000 <= Date.now()) {
    return { ok: false, status: 401, reason: "expired_token" };
  }

  const fp = await tokenFingerprint(token);
  const hit = authCache.get(fp);
  if (hit && hit.until > Date.now()) {
    return { ok: true, userId: hit.userId, tenantId: hit.tenantId };
  }
  if (hit) authCache.delete(fp);

  let res;
  try {
    res = await fetch(`${env.SUPABASE_URL}/auth/v1/user`, {
      method: "GET",
      headers: {
        apikey: env.SUPABASE_ANON_KEY,
        Authorization: `Bearer ${token}`,
      },
    });
  } catch {
    return { ok: false, status: 503, reason: "auth_unavailable" };
  }

  if (res.status === 401 || res.status === 403) {
    return { ok: false, status: 401, reason: "invalid_token" };
  }
  if (!res.ok) {
    return { ok: false, status: 503, reason: "auth_unavailable" };
  }

  let userId;
  try {
    const user = await res.json();
    userId = user && (user.id || (user.user && user.user.id));
  } catch {
    return { ok: false, status: 503, reason: "auth_bad_response" };
  }
  if (!userId || typeof userId !== "string") {
    return { ok: false, status: 401, reason: "no_subject" };
  }

  const t = await resolveTenant(env, token, userId);
  if (!t.ok) return t;

  const ttlEnd = exp !== null ? Math.min(Date.now() + AUTH_CACHE_TTL_MS, exp * 1000) : Date.now() + AUTH_CACHE_TTL_MS;
  if (authCache.size >= AUTH_CACHE_MAX) authCache.clear();
  authCache.set(fp, { userId, tenantId: t.tenantId, until: ttlEnd });
  return { ok: true, userId, tenantId: t.tenantId };
}

/** بوابةُ الحصة — **مانعةٌ عند الفشل** (م363/W-02). */
async function quotaGate(env, token, addBytes, cors) {
  if (!env.SUPABASE_URL || !env.SUPABASE_ANON_KEY) {
    return json({ error: "quota_check_unavailable", reason: "not_configured" }, 503, cors);
  }
  let guard;
  try {
    guard = await fetch(`${env.SUPABASE_URL}/rest/v1/rpc/storage_can_upload`, {
      method: "POST",
      headers: {
        apikey: env.SUPABASE_ANON_KEY,
        Authorization: `Bearer ${token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ p_add_bytes: addBytes }),
    });
  } catch {
    return json({ error: "quota_check_unavailable", reason: "unreachable" }, 503, cors);
  }
  if (!guard.ok) {
    return json({ error: "quota_check_unavailable", reason: `status_${guard.status}` }, 503, cors);
  }
  let q;
  try {
    q = await guard.json();
  } catch {
    return json({ error: "quota_check_unavailable", reason: "bad_response" }, 503, cors);
  }
  if (!q || typeof q !== "object" || typeof q.allowed !== "boolean") {
    return json({ error: "quota_check_unavailable", reason: "bad_shape" }, 503, cors);
  }
  if (q.enforced === true && q.allowed === false) {
    return json({ error: "storage_full", used: q.used, quota: q.quota }, 413, cors);
  }
  return null; // مسموح
}

/**
 * يُنقّي مقطعاً يدخل مفتاحَ الكائن: لا شرطاتٍ مائلة ولا محارفَ غريبة ولا
 * نقاطَ متتالية. كلُّ مفتاحٍ ثلاثةُ مقاطعَ أوّلُها معرّفُ المالك (النطاق).
 */
function safeSegment(s, fallback) {
  const cleaned = String(s || "")
    .replace(/[^A-Za-z0-9._-]/g, "_")
    .replace(/\.{2,}/g, "_")
    .replace(/^[.]/, "_")
    .slice(0, 120);
  return cleaned.length ? cleaned : fallback;
}

const MAX_BYTES = 5 * 1024 * 1024;

var index_default = {
  async fetch(request, env) {
    const url = new URL(request.url);
    const cors = {
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Methods": "GET,POST,DELETE,OPTIONS",
      "Access-Control-Allow-Headers": "Content-Type,Authorization,X-Patient-Name,X-File-Name,X-Tenant-Id",
      "Access-Control-Expose-Headers": "X-File-Name,X-Patient-Name,X-Upload-Date",
    };
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: cors });
    }

    const allowQuery = env.ALLOW_QUERY_TOKEN === undefined
      ? ALLOW_QUERY_TOKEN_DEFAULT
      : !(env.ALLOW_QUERY_TOKEN === "0" || env.ALLOW_QUERY_TOKEN === false);
    const auth = request.headers.get("Authorization") || "";
    const headerToken = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
    const token = headerToken || (allowQuery ? (url.searchParams.get("token") || "") : "");
    if (!token) return json({ error: "Unauthorized" }, 401, cors);

    // ── نقطةُ التحقّق الموحّدة: قبل **كلِّ** عملية ملفّ بلا استثناء ──
    const v = await verifyToken(env, token);
    if (!v.ok) {
      const err = v.status === 503 ? "auth_unavailable"
        : v.status === 403 ? "membership_revoked" : "Invalid token";
      return json({ error: err, reason: v.reason }, v.status, cors);
    }
    const userId = v.userId;     // هويةُ الرافع — من نتيجة التحقّق وحدَها
    const tenantId = v.tenantId; // نطاقُ التخزين — من الخادم وحده

    // ترويسةُ العميل تلميحٌ لا مصدرُ حقيقة: المخالفةُ ⇒ منع.
    const hinted = (request.headers.get("X-Tenant-Id") || "").trim();
    if (hinted && hinted !== tenantId) {
      return json({ error: "Forbidden", reason: "tenant_mismatch" }, 403, cors);
    }

    const path = url.pathname;
    try {
      if (request.method === "POST" && path === "/upload") {
        const declared = Number(request.headers.get("Content-Length") || "0");
        if (Number.isFinite(declared) && declared > MAX_BYTES) {
          return json({ error: "File too large (max 5MB)" }, 413, cors);
        }
        const patientName = safeSegment(request.headers.get("X-Patient-Name"), "unknown");
        const fileName = safeSegment(request.headers.get("X-File-Name"), `img_${Date.now()}.jpg`);
        const body = await request.arrayBuffer();
        if (body.byteLength > MAX_BYTES) {
          return json({ error: "File too large (max 5MB)" }, 413, cors);
        }
        const blocked = await quotaGate(env, token, body.byteLength, cors);
        if (blocked) return blocked;

        // م378 — مفتاحٌ حتميٌّ بلا Date.now(): إعادةُ الرفع تدهس الكائنَ نفسَه.
        // م10-هـ — البادئةُ نطاقُ المالك (tenantId)؛ للمالك = userId كما كان.
        const key = `${tenantId}/${patientName}/${fileName}`;
        await env.XRAY_BUCKET.put(key, body, {
          customMetadata: {
            patientName,
            fileName,
            userId,
            tenantId,
            uploadDate: new Date().toISOString().substring(0, 10),
          },
        });
        return json({ success: true, key, url: `/image/${encodeURIComponent(key)}` }, 200, cors);
      }

      if (request.method === "GET" && path.startsWith("/image/")) {
        const key = decodeURIComponent(path.replace("/image/", ""));
        if (!key.startsWith(tenantId + "/")) return json({ error: "Forbidden" }, 403, cors);
        const obj = await env.XRAY_BUCKET.get(key);
        if (!obj) return json({ error: "Not found" }, 404, cors);
        return new Response(obj.body, {
          headers: {
            ...cors,
            "Content-Type": obj.httpMetadata?.contentType || "image/jpeg",
            // صورةُ مريضٍ ملكُ حسابٍ واحد: private لا public.
            "Cache-Control": "private, max-age=31536000",
          },
        });
      }

      if (request.method === "HEAD" && path.startsWith("/image/")) {
        const key = decodeURIComponent(path.replace("/image/", ""));
        if (!key.startsWith(tenantId + "/")) return new Response(null, { status: 403, headers: cors });
        const obj = await env.XRAY_BUCKET.head(key);
        if (!obj) return new Response(null, { status: 404, headers: cors });
        return new Response(null, {
          status: 200,
          headers: { ...cors, "Content-Length": String(obj.size ?? 0) },
        });
      }

      if (request.method === "GET" && path.startsWith("/list/")) {
        const patientName = decodeURIComponent(path.replace("/list/", ""));
        const prefix = `${tenantId}/${patientName}/`;
        const listed = await env.XRAY_BUCKET.list({ prefix });
        const items = (listed.objects || []).map((o) => ({
          key: o.key,
          name: o.customMetadata?.fileName || o.key.split("/").pop(),
          date: o.customMetadata?.uploadDate || o.uploaded?.toISOString?.()?.substring(0, 10) || "",
          size: o.size,
          url: `/image/${encodeURIComponent(o.key)}`,
        }));
        return json({ items }, 200, cors);
      }

      if (request.method === "DELETE" && path.startsWith("/image/")) {
        const key = decodeURIComponent(path.replace("/image/", ""));
        if (!key.startsWith(tenantId + "/")) return json({ error: "Forbidden" }, 403, cors);
        await env.XRAY_BUCKET.delete(key);
        return json({ success: true }, 200, cors);
      }

      return json({ error: "Not found" }, 404, cors);
    } catch (e) {
      // لا نكشف تفاصيلَ داخلية ولا نطبع رمزاً ولا اسمَ مريض.
      return json({ error: "internal_error" }, 500, cors);
    }
  },
};

export { index_default as default };
