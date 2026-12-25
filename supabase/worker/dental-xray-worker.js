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

/** مهلةُ سماحٍ عابرةٌ للقراءة فقط (GET/HEAD) عند تعثّر Supabase مؤقتاً (5 دقائق). */
const AUTH_STALE_GRACE_MS = 5 * 60_000;

/** مهلةُ نداءات Supabase لتجنّب التعليق الطويل عند انقطاعٍ عابر. */
const SUPABASE_TIMEOUT_MS = 6_000;

/** أقصى عددِ مدخلاتٍ في الذاكرة (حمايةٌ من التضخّم في عاملٍ طويل العمر). */
const AUTH_CACHE_MAX = 500;

const authCache = new Map(); // بصمةُ الرمز → { userId, tenantId, until, staleUntil }

const json = (body, status, cors, extraHeaders = {}) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json", ...extraHeaders },
  });

async function fetchWithTimeout(url, options, timeoutMs = SUPABASE_TIMEOUT_MS) {
  const ctl = new AbortController();
  const id = setTimeout(() => ctl.abort(), timeoutMs);
  try {
    return await fetch(url, { ...options, signal: ctl.signal });
  } finally {
    clearTimeout(id);
  }
}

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
 *   { ok: false, status: 403, reason: "membership_revoked", fatal: true }
 *   { ok: false, status: 503, reason, transient: true }   تعذّرُ السؤال ⇒ **منع** (أو سماحٌ بائتٌ للـGET فقط)
 */
async function resolveTenant(env, token, userId) {
  let res;
  try {
    res = await fetchWithTimeout(`${env.SUPABASE_URL}/rest/v1/rpc/my_membership`, {
      method: "POST",
      headers: {
        apikey: env.SUPABASE_ANON_KEY,
        Authorization: `Bearer ${token}`,
        "Content-Type": "application/json",
      },
      body: "{}",
    });
  } catch {
    return { ok: false, status: 503, reason: "membership_unavailable", transient: true };
  }
  if (res.status === 401 || res.status === 403) {
    return { ok: false, status: 401, reason: "invalid_token", fatal: true };
  }
  if (!res.ok) {
    return { ok: false, status: 503, reason: `membership_status_${res.status}`, transient: true };
  }
  let m;
  try {
    m = await res.json();
  } catch {
    return { ok: false, status: 503, reason: "membership_bad_response", transient: true };
  }
  if (!m || typeof m !== "object") {
    return { ok: false, status: 503, reason: "membership_bad_shape", transient: true };
  }
  if (m.error === "membership_revoked") {
    return { ok: false, status: 403, reason: "membership_revoked", fatal: true };
  }
  if (m.error) {
    return { ok: false, status: 401, reason: String(m.error).slice(0, 40), fatal: true };
  }
  if (m.is_owner === true) {
    // المالك: النطاقُ هو معرّفُه نفسُه (السلوكُ القديم حرفياً).
    return { ok: true, tenantId: userId };
  }
  if (m.active !== true) {
    return { ok: false, status: 403, reason: "membership_revoked", fatal: true };
  }
  const t = typeof m.tenant_id === "string" ? m.tenant_id : "";
  if (!UUID_RE.test(t)) {
    return { ok: false, status: 503, reason: "membership_bad_tenant", transient: true };
  }
  return { ok: true, tenantId: t };
}

/**
 * التحقّقُ الموحَّد. يعيد:
 *   { ok: true,  userId, tenantId, authCache: "hit" | "fresh" | "stale" }
 *   { ok: false, status: 401|403|503, reason }
 */
async function verifyToken(env, token, { allowStaleReadOnly = false } = {}) {
  if (!token || token.split(".").length !== 3) {
    return { ok: false, status: 401, reason: "malformed_token" };
  }
  if (!env.SUPABASE_URL || !env.SUPABASE_ANON_KEY) {
    return { ok: false, status: 503, reason: "auth_not_configured" };
  }

  const now = Date.now();
  const exp = localExpSeconds(token);
  if (exp !== null && exp * 1000 <= now) {
    return { ok: false, status: 401, reason: "expired_token" };
  }

  const fp = await tokenFingerprint(token);
  const hit = authCache.get(fp);
  if (hit && hit.until > now) {
    return { ok: true, userId: hit.userId, tenantId: hit.tenantId, authCache: "hit" };
  }
  const staleHit = (hit && hit.staleUntil > now) ? hit : null;
  if (hit && !staleHit) authCache.delete(fp);

  let res;
  try {
    res = await fetchWithTimeout(`${env.SUPABASE_URL}/auth/v1/user`, {
      method: "GET",
      headers: {
        apikey: env.SUPABASE_ANON_KEY,
        Authorization: `Bearer ${token}`,
      },
    });
  } catch {
    if (allowStaleReadOnly && staleHit) {
      return { ok: true, userId: staleHit.userId, tenantId: staleHit.tenantId, authCache: "stale" };
    }
    return { ok: false, status: 503, reason: "auth_unavailable" };
  }

  if (res.status === 401 || res.status === 403) {
    authCache.delete(fp);
    return { ok: false, status: 401, reason: "invalid_token" };
  }
  if (!res.ok) {
    if (allowStaleReadOnly && staleHit) {
      return { ok: true, userId: staleHit.userId, tenantId: staleHit.tenantId, authCache: "stale" };
    }
    return { ok: false, status: 503, reason: "auth_unavailable" };
  }

  let userId;
  try {
    const user = await res.json();
    userId = user && (user.id || (user.user && user.user.id));
  } catch {
    if (allowStaleReadOnly && staleHit) {
      return { ok: true, userId: staleHit.userId, tenantId: staleHit.tenantId, authCache: "stale" };
    }
    return { ok: false, status: 503, reason: "auth_bad_response" };
  }
  if (!userId || typeof userId !== "string") {
    authCache.delete(fp);
    return { ok: false, status: 401, reason: "no_subject" };
  }

  const t = await resolveTenant(env, token, userId);
  if (!t.ok) {
    if (t.fatal) {
      // عضويةٌ مسحوبةٌ أو موقوفةٌ أو رمزٌ غير صالح ⇒ إبطالٌ فوريٌّ للمخبأ بلا سماح بائت.
      authCache.delete(fp);
      return t;
    }
    if (allowStaleReadOnly && staleHit && staleHit.userId === userId) {
      return { ok: true, userId: staleHit.userId, tenantId: staleHit.tenantId, authCache: "stale" };
    }
    return t;
  }

  const expMs = exp !== null ? exp * 1000 : now + AUTH_CACHE_TTL_MS + AUTH_STALE_GRACE_MS;
  const ttlEnd = Math.min(now + AUTH_CACHE_TTL_MS, expMs);
  const staleEnd = Math.min(ttlEnd + AUTH_STALE_GRACE_MS, expMs);
  if (authCache.size >= AUTH_CACHE_MAX) {
    const firstKey = authCache.keys().next().value;
    if (firstKey !== undefined) authCache.delete(firstKey);
  }
  authCache.set(fp, { userId, tenantId: t.tenantId, until: ttlEnd, staleUntil: staleEnd });
  return { ok: true, userId, tenantId: t.tenantId, authCache: "fresh" };
}

/** بوابةُ الحصة — **مانعةٌ عند الفشل** (م363/W-02). */
async function quotaGate(env, token, addBytes, cors) {
  if (!env.SUPABASE_URL || !env.SUPABASE_ANON_KEY) {
    return json({ error: "quota_check_unavailable", reason: "not_configured" }, 503, cors);
  }
  let guard;
  try {
    guard = await fetchWithTimeout(`${env.SUPABASE_URL}/rest/v1/rpc/storage_can_upload`, {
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
  if (q.allowed === false) {
    if (q.reason === "xray_disabled") {
      return json({ error: "xray_disabled" }, 403, cors);
    }
    if (q.enforced === true) {
      return json({ error: "storage_full", used: q.used, quota: q.quota }, 413, cors);
    }
    return json({ error: "upload_denied" }, 403, cors);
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

/**
 * يستخرج المسار النسبي (patient/file) بعد بادئة tenantId و full/|thumb/ الاختيارية.
 * يرفض أي مقطعٍ فارغٍ أو `..` لمنع اختراق المسار.
 */
function extractRelKey(rawKey, tenantId) {
  if (!rawKey || !rawKey.startsWith(tenantId + "/")) return null;
  let rest = rawKey.slice(tenantId.length + 1);
  if (rest.startsWith("full/")) {
    rest = rest.slice(5);
  } else if (rest.startsWith("thumb/")) {
    rest = rest.slice(6);
  }
  const parts = rest.split("/");
  if (parts.length === 0 || parts.some((seg) => !seg || seg === "." || seg === "..")) {
    return null;
  }
  return parts.map((seg) => safeSegment(seg, "_")).join("/");
}

function safeDecode(s) {
  try {
    return decodeURIComponent(s);
  } catch {
    return null;
  }
}

const MAX_BYTES = 5 * 1024 * 1024;

var index_default = {
  async fetch(request, env) {
    const url = new URL(request.url);
    const cors = {
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Methods": "GET,POST,PUT,HEAD,DELETE,OPTIONS",
      "Access-Control-Allow-Headers": "Content-Type,Authorization,X-Patient-Name,X-File-Name,X-Tenant-Id,X-Xray-Variant",
      "Access-Control-Expose-Headers": "X-File-Name,X-Patient-Name,X-Upload-Date,X-Thumb-Source,X-Auth-Cache,ETag,X-Bytes-Length,X-Content-SHA256",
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
    const isReadOnly = request.method === "GET" || request.method === "HEAD";
    const v = await verifyToken(env, token, { allowStaleReadOnly: isReadOnly });
    if (!v.ok) {
      const err = v.status === 503 ? "auth_unavailable"
        : v.status === 403 ? "membership_revoked" : "Invalid token";
      return json({ error: err, reason: v.reason }, v.status, cors);
    }
    const userId = v.userId;     // هويةُ الرافع — من نتيجة التحقّق وحدَها
    const tenantId = v.tenantId; // نطاقُ التخزين — من الخادم وحده
    const staleHeaders = v.authCache === "stale" ? { "X-Auth-Cache": "stale" } : {};

    // ترويسةُ العميل تلميحٌ لا مصدرُ حقيقة: المخالفةُ ⇒ منع.
    const hinted = (request.headers.get("X-Tenant-Id") || "").trim();
    if (hinted && hinted !== tenantId) {
      return json({ error: "Forbidden", reason: "tenant_mismatch" }, 403, cors);
    }

    const path = url.pathname;
    const isThumbVariant =
      url.searchParams.get("v") === "thumb" ||
      (request.headers.get("X-Xray-Variant") || "").toLowerCase() === "thumb";

    try {
      // Additive, explicitly disabled-by-default exact append protocol.
      // A distinct route prevents old workers from ignoring a new header
      // and accidentally performing an unconditional legacy overwrite.
      const isExactRoute = path === "/qa-exact-append/v1";
      if (isExactRoute && (env.QA_EXACT_XRAY_APPEND !== "1" ||
          env.QA_EXACT_XRAY_OWNER !== tenantId || userId !== tenantId || hinted !== tenantId)) {
        return json({ error: "exact_append_unavailable" }, 403, cors);
      }
      if (isExactRoute && request.method === "GET") {
        return json({ protocol: 1, conditional_create: true }, 200, cors);
      }
      const isExactUpload = isExactRoute && request.method === "PUT";
      const isUploadRoute =
        (request.method === "POST" || request.method === "PUT") && path === "/upload";
      const isPutImageRoute =
        request.method === "PUT" && path.startsWith("/image/");

      if (isUploadRoute || isPutImageRoute || isExactUpload) {
        const declared = Number(request.headers.get("Content-Length") || "0");
        if (Number.isFinite(declared) && declared > MAX_BYTES) {
          return json({ error: "File too large (max 5MB)" }, 413, cors);
        }

        let patientName;
        let fileName;
        let relKey;
        if (isPutImageRoute) {
          const rawKey = safeDecode(path.slice("/image/".length));
          if (!rawKey) return json({ error: "Bad key" }, 400, cors);
          relKey = extractRelKey(rawKey, tenantId);
          if (!relKey) return json({ error: "Forbidden" }, 403, cors);
          const segs = relKey.split("/");
          fileName = segs[segs.length - 1];
          patientName = segs.length > 1 ? segs.slice(0, -1).join("/") : "unknown";
        } else {
          patientName = safeSegment(request.headers.get("X-Patient-Name"), "unknown");
          fileName = safeSegment(request.headers.get("X-File-Name"), `img_${Date.now()}.jpg`);
          relKey = `${patientName}/${fileName}`;
        }

        const exactName = /^qa-exact-v1-[a-z0-9][a-z0-9-]{15,37}-[a-f0-9]{64}\.jpg$/;
        // Legacy routes must not bypass the conditional-create protection.
        if (fileName.startsWith("qa-exact-v1-") && !isExactUpload) {
          return json({ error: "exact_append_route_required" }, 403, cors);
        }
        if (isExactUpload && (!/^[a-f0-9]{16}$/.test(patientName) ||
            !exactName.test(fileName))) {
          return json({ error: "bad_exact_append_key" }, 400, cors);
        }
        const body = await request.arrayBuffer();
        if (body.byteLength > MAX_BYTES) {
          return json({ error: "File too large (max 5MB)" }, 413, cors);
        }
        const blocked = await quotaGate(env, token, body.byteLength, cors);
        if (blocked) return blocked;

        const variant = isThumbVariant ? "thumb" : "full";
        // التخزين المفرَّق: `${tenantId}/thumb/${relKey}` للمصغّرة، و`${tenantId}/full/${relKey}` للأصل.
        const key = isThumbVariant
          ? `${tenantId}/thumb/${relKey}`
          : `${tenantId}/full/${relKey}`;
        const contentType = request.headers.get("Content-Type") || "image/jpeg";
        const digest = isExactUpload
          ? await crypto.subtle.digest("SHA-256", body) : null;
        const digestHex = digest
          ? Array.from(new Uint8Array(digest), b => b.toString(16).padStart(2, "0")).join("")
          : "";
        if (isExactUpload && !isThumbVariant &&
            !fileName.endsWith(`-${digestHex}.jpg`)) {
          return json({ error: "exact_append_digest_mismatch" }, 400, cors);
        }
        const putRes = await env.XRAY_BUCKET.put(key, body, {
          ...(isExactUpload ? {
            onlyIf: new Headers({ "If-None-Match": "*" }),
            sha256: digest,
          } : {}),
          httpMetadata: { contentType },
          customMetadata: {
            ...(isExactUpload ? { exactProtocol: "1", contentSha256: digestHex } : {}),
            patientName,
            fileName,
            userId,
            tenantId,
            variant,
            uploadDate: new Date().toISOString().substring(0, 10),
          },
        });
        if (isExactUpload && !putRes) {
          return json({ error: "exact_append_exists", protocol: 1 }, 412, cors);
        }
        const etag = String(putRes?.etag || putRes?.httpEtag || "").replace(/^"|"$/g, "");
        const size = typeof putRes?.size === "number" ? putRes.size : body.byteLength;
        return json(
          {
            ok: true,
            success: true,
            ...(isExactUpload ? { protocol: 1, sha256: digestHex } : {}),
            variant,
            key,
            size,
            etag,
            ETag: etag,
            "X-Bytes-Length": size,
            url: `/image/${encodeURIComponent(key)}`,
          },
          200,
          cors,
          {
            ...(etag ? { ETag: etag } : {}),
            "X-Bytes-Length": String(size),
          },
        );
      }

      if (request.method === "GET" && path.startsWith("/image/")) {
        const rawKey = safeDecode(path.slice("/image/".length));
        if (!rawKey) return json({ error: "Bad key" }, 400, cors, staleHeaders);
        if (!rawKey.startsWith(tenantId + "/")) return json({ error: "Forbidden" }, 403, cors, staleHeaders);
        const relKey = extractRelKey(rawKey, tenantId);
        if (!relKey) return json({ error: "Forbidden" }, 403, cors, staleHeaders);

        let obj = null;
        let thumbSource = null;
        if (isThumbVariant) {
          obj = await env.XRAY_BUCKET.get(`${tenantId}/thumb/${relKey}`);
          if (obj) {
            thumbSource = "thumb";
          } else {
            obj = await env.XRAY_BUCKET.get(`${tenantId}/full/${relKey}`);
            if (!obj) {
              obj = await env.XRAY_BUCKET.get(`${tenantId}/${relKey}`);
            }
            if (obj) thumbSource = "fallback";
          }
        } else {
          obj = await env.XRAY_BUCKET.get(`${tenantId}/full/${relKey}`);
          if (!obj) {
            obj = await env.XRAY_BUCKET.get(`${tenantId}/${relKey}`);
          }
        }

        if (!obj) return json({ error: "Not found" }, 404, cors, staleHeaders);
        const etag = String(obj.etag || obj.httpEtag || "").replace(/^"|"$/g, "");
        return new Response(obj.body, {
          headers: {
            ...cors,
            ...staleHeaders,
            ...(thumbSource ? { "X-Thumb-Source": thumbSource } : {}),
            ...(etag ? { ETag: etag } : {}),
            ...(typeof obj.size === "number" ? { "X-Bytes-Length": String(obj.size) } : {}),
            "Content-Type": obj.httpMetadata?.contentType || "image/jpeg",
            // صورةُ مريضٍ ملكُ حسابٍ واحد: private لا public.
            "Cache-Control": "private, max-age=31536000",
          },
        });
      }

      if (request.method === "HEAD" && path.startsWith("/image/")) {
        const rawKey = safeDecode(path.slice("/image/".length));
        if (!rawKey) return new Response(null, { status: 400, headers: { ...cors, ...staleHeaders } });
        if (!rawKey.startsWith(tenantId + "/")) {
          return new Response(null, { status: 403, headers: { ...cors, ...staleHeaders } });
        }
        const relKey = extractRelKey(rawKey, tenantId);
        if (!relKey) {
          return new Response(null, { status: 403, headers: { ...cors, ...staleHeaders } });
        }
        let obj = null;
        if (isThumbVariant) {
          obj = await env.XRAY_BUCKET.head(`${tenantId}/thumb/${relKey}`);
        } else {
          obj = await env.XRAY_BUCKET.head(`${tenantId}/full/${relKey}`);
          if (!obj) {
            obj = await env.XRAY_BUCKET.head(`${tenantId}/${relKey}`);
          }
        }
        if (!obj) return new Response(null, { status: 404, headers: { ...cors, ...staleHeaders } });
        const etag = String(obj.etag || obj.httpEtag || "").replace(/^"|"$/g, "");
        return new Response(null, {
          status: 200,
          headers: {
            ...cors,
            ...staleHeaders,
            ...(etag ? { ETag: etag } : {}),
            "Content-Length": String(obj.size ?? 0),
            "X-Bytes-Length": String(obj.size ?? 0),
            ...(obj.customMetadata?.exactProtocol === "1" &&
                /^[a-f0-9]{64}$/.test(obj.customMetadata?.contentSha256 || "")
              ? { "X-Content-SHA256": obj.customMetadata.contentSha256 } : {}),
          },
        });
      }

      if (request.method === "GET" && path.startsWith("/list/")) {
        const rawPatient = safeDecode(path.slice("/list/".length));
        if (!rawPatient) return json({ error: "Bad patient" }, 400, cors, staleHeaders);
        const patientName = safeSegment(rawPatient, "unknown");
        const fullPrefix = `${tenantId}/full/${patientName}/`;
        const legacyPrefix = `${tenantId}/${patientName}/`;
        const [fullList, legacyList] = await Promise.all([
          env.XRAY_BUCKET.list({ prefix: fullPrefix }),
          env.XRAY_BUCKET.list({ prefix: legacyPrefix }),
        ]);
        const byKey = new Map();
        for (const o of [...(fullList.objects || []), ...(legacyList.objects || [])]) {
          if (!o.key || o.key.startsWith(`${tenantId}/thumb/`)) continue;
          byKey.set(o.key, {
            key: o.key,
            name: o.customMetadata?.fileName || o.key.split("/").pop(),
            date: o.customMetadata?.uploadDate || o.uploaded?.toISOString?.()?.substring(0, 10) || "",
            size: o.size,
            url: `/image/${encodeURIComponent(o.key)}`,
          });
        }
        return json({ items: [...byKey.values()] }, 200, cors, staleHeaders);
      }

      if (request.method === "DELETE" && path.startsWith("/image/")) {
        const rawKey = safeDecode(path.slice("/image/".length));
        if (!rawKey) return json({ error: "Bad key" }, 400, cors);
        if (!rawKey.startsWith(tenantId + "/")) return json({ error: "Forbidden" }, 403, cors);
        const relKey = extractRelKey(rawKey, tenantId);
        if (!relKey) return json({ error: "Forbidden" }, 403, cors);
        await Promise.all([
          env.XRAY_BUCKET.delete(`${tenantId}/full/${relKey}`),
          env.XRAY_BUCKET.delete(`${tenantId}/thumb/${relKey}`),
          env.XRAY_BUCKET.delete(`${tenantId}/${relKey}`),
        ]);
        return json({ success: true }, 200, cors);
      }

      return json({ error: "Not found" }, 404, cors, staleHeaders);
    } catch (e) {
      // لا نكشف تفاصيلَ داخلية ولا نطبع رمزاً ولا اسمَ مريض.
      return json({ error: "internal_error" }, 500, cors);
    }
  },
};

export { index_default as default };
