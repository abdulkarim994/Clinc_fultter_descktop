// dental-xray-worker — عاملُ Cloudflare لصور الأشعة (R2 bucket: XRAY_BUCKET)
//
// ============================================================================
//  م363 — 🔴 W-01: المصادقةُ صارت تحقّقاً حقيقياً لا فكَّ base64
// ============================================================================
//
//  ## ما كان (الجذرُ المقيس على المصدر المنشور)
//
//      const payload = JSON.parse(atob(token.split(".")[1]));
//      userId = payload.sub;
//
//  فكُّ الحمولة **ليس مصادقة**: لا توقيعَ ولا مُصدِرَ ولا صلاحيةَ زمن. وكلُّ
//  مسارات الملفات (رفعٌ وقراءةٌ وسردٌ وحذف) كانت تُشتقّ نطاقَها من `sub`
//  غيرِ المتحقَّق. فمن يعرف معرّفَ حسابٍ (uuid) يستطيع صناعةَ رمزٍ مزيَّفٍ
//  بثلاثة أجزاءٍ ثم: سردَ صور ذلك الحساب · تنزيلَها · حذفَها · والكتابةَ في
//  نطاقه. وأسوأُ من ذلك: **بلا حسابٍ أصلاً** يستطيع أيُّ أحدٍ رفعَ ملفاتٍ
//  بمعرّفٍ يختاره هو، فيملأ سلّةَ المالك على حسابه.
//
//  ## ما صار (نقطةُ تحقّقٍ موحّدةٌ قبل أيِّ عملية ملفّ)
//
//  • `verifyToken` تسأل Supabase Auth نفسَه (`GET /auth/v1/user`) — فهو
//    الطرفُ الذي أصدر الرمزَ ويملك مفتاحَه، فيتحقّق من التوقيع والمُصدِر
//    والصلاحية والإبطال معاً. ولا نستمدّ الهويةَ إلا من **نتيجة التحقّق**.
//  • فشلُ التحقّق **يمنع** (401)، وتعذُّرُ خدمة التحقّق **يمنع** (503) —
//    لا سماحَ ضمنيّاً في أيِّ فرع.
//  • ذاكرةٌ قصيرةُ العمر (60ث) للرموز الصحيحة كي لا يدفع معرضُ الصور
//    نداءَ تحقّقٍ لكلِّ صورة؛ ومفتاحُها **بصمةُ** الرمز لا الرمز.
//  • الرمزُ المنتهي زمنياً يُرفض محلياً قبل أيِّ نداءٍ (توفيرٌ لا بديلٌ عن
//    التحقّق: التحقّقُ الخادميُّ يبقى إلزامياً لكلِّ رمزٍ غيرِ مخبَّأ).
//
//  ## م363 — 🔴 W-02: بوابةُ الحصة صارت مانعةً عند الفشل
//
//  كان فحصُ `storage_can_upload` داخل `try/catch` يمنع فقط عند ردٍّ ناجحٍ
//  يقول `enforced && !allowed`، وكلُّ ما عدا ذلك (ردٌّ غيرُ ناجح · استثناءٌ ·
//  ربطٌ غائب) **يمضي إلى التخزين**. صار: غيابُ الربط أو فشلُ الفحص أو ردٌّ
//  غيرُ متوقَّع ⇒ **منعٌ** بـ503 مع سببٍ منقَّح، والرفضُ الصريح ⇒ 413.
//
//  ## توافقُ العميل — متحقَّقٌ من المصدر لا مفترَضاً
//
//  `lib/data/cloud/r2_client.dart` يرسل الرمزَ في **ترويسة** `Authorization`
//  في كلِّ مسار (`upload`/`image`/`head`/`delete`) ولا يستعمل `?token=`
//  إطلاقاً، ولا يُنادي `/list/` أصلاً. فالتحقّقُ التشفيريُّ لا يكسر شيئاً:
//  الرموزُ التي يرسلها التطبيق حقيقيةٌ وموقَّعةٌ من Supabase.
//  وأمّا `?token=` فيبقى مقبولاً **متحقَّقاً منه** (توافقٌ خلفيٌّ لأيِّ نسخةٍ
//  قديمة) ويمكن إطفاؤه بعلَمٍ واحد — انظر [ALLOW_QUERY_TOKEN].
//
//  ## ما لم يتغيّر بقصد
//  • حارسُ الملكية بالبادئة (`key.startsWith(userId + "/")`) باقٍ كما هو.
//  • اشتقاقُ المفتاح خادميٌّ (لا يُقبل مفتاحٌ من العميل) — كما كان.
//  • حدُّ 5MB باقٍ، وأُضيف فحصُ `Content-Length` **قبل** قراءة الجسم.

/** يقبل `?token=` أيضاً (متحقَّقاً منه). اجعلها "0" لإلزام الترويسة وحدها. */
const ALLOW_QUERY_TOKEN_DEFAULT = true;

/** عمرُ ذاكرة الرموز الصحيحة (ثانية) — قصيرٌ كي يسري الإبطالُ سريعاً. */
const AUTH_CACHE_TTL_MS = 60_000;

/** أقصى عددِ مدخلاتٍ في الذاكرة (حمايةٌ من التضخّم في عاملٍ طويل العمر). */
const AUTH_CACHE_MAX = 500;

const authCache = new Map(); // بصمةُ الرمز → { userId, until }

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

/**
 * التحقّقُ الموحَّد. يعيد:
 *   { ok: true,  userId }
 *   { ok: false, status: 401, reason }  رمزٌ غيرُ صالحٍ أو منتهٍ أو مُبطَل
 *   { ok: false, status: 503, reason }  خدمةُ التحقّق متعذّرة ⇒ **منع**
 */
async function verifyToken(env, token) {
  if (!token || token.split(".").length !== 3) {
    return { ok: false, status: 401, reason: "malformed_token" };
  }
  if (!env.SUPABASE_URL || !env.SUPABASE_ANON_KEY) {
    // لا ربطَ ⇒ لا تحقّقَ ⇒ لا سماح. (غيابُ الإعداد عطلٌ لا إعفاء.)
    return { ok: false, status: 503, reason: "auth_not_configured" };
  }

  const exp = localExpSeconds(token);
  if (exp !== null && exp * 1000 <= Date.now()) {
    return { ok: false, status: 401, reason: "expired_token" };
  }

  const fp = await tokenFingerprint(token);
  const hit = authCache.get(fp);
  if (hit && hit.until > Date.now()) return { ok: true, userId: hit.userId };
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
    // 5xx أو أيُّ ردٍّ غيرِ متوقَّع: لا نُحوّله سماحاً.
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

  const ttlEnd = exp !== null ? Math.min(Date.now() + AUTH_CACHE_TTL_MS, exp * 1000) : Date.now() + AUTH_CACHE_TTL_MS;
  if (authCache.size >= AUTH_CACHE_MAX) authCache.clear();
  authCache.set(fp, { userId, until: ttlEnd });
  return { ok: true, userId };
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
 * يُنقّي مقطعاً يدخل مفتاحَ الكائن: لا شرطاتٍ مائلة ولا محارفَ غريبة **ولا
 * نقاطَ متتالية**. مساحةُ مفاتيح R2 مسطّحةٌ فلا «صعودَ مجلدات» أصلاً، لكن
 * المقطعَ النظيفَ يجعل الثابتَ قابلاً للتأكيد: كلُّ مفتاحٍ ثلاثةُ مقاطعَ
 * أوّلُها معرّفُ المالك.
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
      "Access-Control-Allow-Headers": "Content-Type,Authorization,X-Patient-Name,X-File-Name",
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
      return json(
        { error: v.status === 503 ? "auth_unavailable" : "Invalid token", reason: v.reason },
        v.status,
        cors,
      );
    }
    const userId = v.userId; // من نتيجة التحقّق وحدَها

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

        // م378 — 🔴 **مفتاحٌ حتميٌّ بلا `Date.now()`.**
        //
        //   كان: `${userId}/${patientName}/${Date.now()}_${fileName}` ⇒ كلُّ
        //   طلبٍ يسكّ مفتاحاً جديداً، فرفعتان لنفس البايتات **كائنان**
        //   قطعاً ولا تصادمَ ممكن. وذلك جذرُ تكرار الصور المُبلَّغ عنه:
        //   إعادةُ المحاولة (يدويّةً أو من مؤقّت 30 ثانية أو من إعادةِ طلبِ
        //   العميل الثلاثية) كانت تُنتج نسخةً في كلِّ مرّة.
        //
        //   و`fileName` يحمل أصلاً طابعاً زمنياً **من العميل** (بنيةُ معرّف
        //   الصفّ `<ملي>_<الملف>`) ⇒ التفرّدُ محفوظٌ بلا طابعِ الخادم،
        //   والحتميّةُ تجعل إعادةَ الرفع **تدهس الكائنَ نفسَه**: إدمپوتنسيّةٌ
        //   بنيويّةٌ لا مُدارة.
        //
        //   ⚠️ والمقطعان مُنقَّحان بـ`safeSegment` سلفاً (‏[A-Za-z0-9._-] وسقفُ
        //   120): `patientName` بصمةٌ سداسيّةٌ من 16 خانةً (لا اسمٌ خامّ)
        //   فلا خطرَ اقتطاعٍ ولا تصادمَ أسماء.
        const key = `${userId}/${patientName}/${fileName}`;
        await env.XRAY_BUCKET.put(key, body, {
          customMetadata: {
            patientName,
            fileName,
            userId,
            uploadDate: new Date().toISOString().substring(0, 10),
          },
        });
        return json({ success: true, key, url: `/image/${encodeURIComponent(key)}` }, 200, cors);
      }

      if (request.method === "GET" && path.startsWith("/image/")) {
        const key = decodeURIComponent(path.replace("/image/", ""));
        if (!key.startsWith(userId + "/")) return json({ error: "Forbidden" }, 403, cors);
        const obj = await env.XRAY_BUCKET.get(key);
        if (!obj) return json({ error: "Not found" }, 404, cors);
        return new Response(obj.body, {
          headers: {
            ...cors,
            "Content-Type": obj.httpMetadata?.contentType || "image/jpeg",
            // م363 — صورةُ مريضٍ ملكُ حسابٍ واحد: `private` لا `public`،
            // فلا تُخزَّن في وسيطٍ مشترك (والرمزُ قد يمرّ في الرابط).
            "Cache-Control": "private, max-age=31536000",
          },
        });
      }

      if (request.method === "HEAD" && path.startsWith("/image/")) {
        const key = decodeURIComponent(path.replace("/image/", ""));
        if (!key.startsWith(userId + "/")) return new Response(null, { status: 403, headers: cors });
        const obj = await env.XRAY_BUCKET.head(key);
        if (!obj) return new Response(null, { status: 404, headers: cors });
        return new Response(null, {
          status: 200,
          headers: { ...cors, "Content-Length": String(obj.size ?? 0) },
        });
      }

      if (request.method === "GET" && path.startsWith("/list/")) {
        const patientName = decodeURIComponent(path.replace("/list/", ""));
        const prefix = `${userId}/${patientName}/`;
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
        if (!key.startsWith(userId + "/")) return json({ error: "Forbidden" }, 403, cors);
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
