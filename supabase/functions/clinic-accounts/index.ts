// clinic-accounts — إدارة «حسابات العيادات» (أعضاء المستأجر) — للمالك وحده.
//
// Deno (Supabase Edge Functions). لا يُنفَّذ من هنا؛ النشر في README.md.
//
// الأفعال (POST JSON { action, ... }):
//   list
//   create          { email, password, label, role: 'admin'|'clinic', clinics[] }
//   update_clinics  { user_id, clinics[] }
//   update_permissions { user_id, permissions }
//   revoke          { user_id }
//   reactivate      { user_id }
//   reset_password  { user_id, password }
//
// الأمان:
//   • مفتاح service-role يأتي من البيئة فقط (SUPABASE_SERVICE_ROLE_KEY) ولا يُرسَل
//     للعميل أبداً.
//   • المنادي: JWT صالح، وهو **مالك**: لا صفَّ له في app_private.tenant_members.
//     أي عضو (admin أو clinic) يُرفض بـ forbidden_not_owner.
//   • كل فعلٍ على عضوٍ يتحقق أن العضو تابعٌ لمستأجر المنادي (tenant_id = caller).
//   • معرّفات العيادات تُتحقق من قائمة عيادات المالك (app_private.clinic_names_full:
//     app.config + صفوف cfg:l:clinics:*) — لا نثق بالعميل.
//
// لماذا اتصال Postgres المباشر لجداول app_private؟
//   مخطط app_private غير مكشوف عبر PostgREST (وهذا مقصود: لا يجوز كشفه).
//   فنستعمل SUPABASE_DB_URL (متاح تلقائياً داخل Edge Functions) مع مكتبة
//   postgres، وsupabase-js لما يخصّ Auth (الجلسة والمستخدمون).

import { createClient } from "npm:@supabase/supabase-js@2";
import postgres from "npm:postgres@3";

const CORS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

// رموز أخطاء ثابتة + رسالة عربية صديقة للعرض مباشرةً.
const ERR: Record<string, { status: number; ar: string }> = {
  method_not_allowed: { status: 405, ar: "الطريقة غير مدعومة" },
  unauthorized: { status: 401, ar: "انتهت الجلسة — سجّل الدخول من جديد" },
  forbidden_not_owner: { status: 403, ar: "هذه العملية للمالك فقط" },
  bad_request: { status: 400, ar: "بيانات الطلب غير مكتملة" },
  invalid_email: { status: 400, ar: "البريد الإلكتروني غير صالح" },
  weak_password: { status: 400, ar: "كلمة المرور قصيرة (8 أحرف على الأقل)" },
  invalid_role: { status: 400, ar: "الدور غير صالح" },
  clinics_required: { status: 400, ar: "اختر عيادةً واحدةً على الأقل" },
  invalid_clinics: {
    status: 400,
    ar: "إحدى العيادات المختارة غير موجودة في إعدادات الحساب",
  },
  email_exists: { status: 409, ar: "هذا البريد مسجَّل من قبل" },
  not_found: { status: 404, ar: "الحساب غير موجود ضمن حسابات عياداتك" },
  invalid_permissions: { status: 400, ar: "صلاحيات الحساب غير صالحة" },
  xrays_unavailable: {
    status: 400,
    ar: "الأشعة غير متاحة حتى تأمين خدمة الصور",
  },
  server_error: { status: 500, ar: "خطأ في الخادم — حاول مجدداً" },
};

class ApiError extends Error {
  code: string;
  constructor(code: string) {
    super(code);
    this.code = code;
  }
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, "Content-Type": "application/json; charset=utf-8" },
  });
}

function fail(code: string): Response {
  const e = ERR[code] ?? ERR.server_error;
  return json({ ok: false, error: code, message: e.ar }, e.status);
}

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// حظرٌ «طويل» لا نهائياً عملياً (≈100 سنة). صيغة Go duration كما يقبلها GoTrue.
const LONG_BAN = "876000h";
const PERMISSION_KEYS = ["patients_records", "xrays", "finance", "inventory"] as const;

export function normalizeClinicPermissions(value: unknown): Record<string, boolean> {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    throw new ApiError("invalid_permissions");
  }
  const input = value as Record<string, unknown>;
  for (const [key, flag] of Object.entries(input)) {
    if (!(PERMISSION_KEYS as readonly string[]).includes(key) || typeof flag !== "boolean") {
      throw new ApiError("invalid_permissions");
    }
  }
  if (input.xrays === true) throw new ApiError("xrays_unavailable");
  return Object.fromEntries(PERMISSION_KEYS.map((key) => [key, input[key] === true]));
}

export function assertOwnerAccess(hasTenantMembership: boolean): void {
  if (hasTenantMembership) throw new ApiError("forbidden_not_owner");
}

type JsonValue =
  | string
  | number
  | boolean
  | null
  | JsonValue[]
  | { [key: string]: JsonValue };

type TransactionSql = (
  strings: TemplateStringsArray,
  ...values: any[]
) => unknown;

export async function updateMemberPermissionsWithEpoch(
  begin: (work: (tx: TransactionSql) => Promise<void>) => Promise<unknown>,
  userId: string,
  tenantId: string,
  permissions: Record<string, boolean>,
): Promise<void> {
  await begin(async (tx) => {
    await tx`update app_private.tenant_members
                set permissions = ${JSON.stringify(permissions)}::text::jsonb,
                    epoch = epoch + 1
              where user_id = ${userId} and tenant_id = ${tenantId}
                and role = 'clinic'`;
  });
}

function asClinicList(v: unknown): string[] {
  if (!Array.isArray(v)) throw new ApiError("bad_request");
  const out: string[] = [];
  for (const c of v) {
    if (typeof c !== "string") throw new ApiError("bad_request");
    const t = c.trim();
    if (t && !out.includes(t)) out.push(t);
  }
  return out;
}

if (import.meta.main) Deno.serve(async (req: Request): Promise<Response> => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return fail("method_not_allowed");

  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const dbUrl = Deno.env.get("SUPABASE_DB_URL");
  if (!url || !serviceKey || !dbUrl) return fail("server_error");

  // ── ١) هوية المنادي ────────────────────────────────────────────────────
  const auth = req.headers.get("Authorization") ?? "";
  const jwt = auth.toLowerCase().startsWith("bearer ") ? auth.slice(7).trim() : "";
  if (!jwt) return fail("unauthorized");

  const admin = createClient(url, serviceKey, {
    auth: { autoRefreshToken: false, persistSession: false },
  });
  const { data: u, error: uerr } = await admin.auth.getUser(jwt);
  if (uerr || !u?.user) return fail("unauthorized");
  const caller = u.user;

  const sql = postgres(dbUrl, { max: 1, prepare: false, idle_timeout: 5 });
  try {
    // ── ٢) المنادي مالك: لا صفَّ له في tenant_members ───────────────────
    const asMember = await sql`
      select 1 from app_private.tenant_members where user_id = ${caller.id} limit 1`;
    try {
      assertOwnerAccess(asMember.length > 0);
    } catch (e) {
      if (e instanceof ApiError) return fail(e.code);
      throw e;
    }

    let body: Record<string, unknown>;
    try {
      body = await req.json();
    } catch {
      return fail("bad_request");
    }
    const action = String(body.action ?? "");

    // عيادات المالك المعتمدة — نفسُ مصدر الحقيقة الخادمي الذي يعتمده حارسُ العيادات:
    // app_private.clinic_names_full (0123) = كتلة app.config (`payload->'value'->'clinics'`)
    // + صفوف العناصر cfg:l:clinics:* الحيّة، مطروحاً منها الشواهد. (المراجعة: الصيغة
    // السابقة قرأت `payload->'clinics'` وهو مسارٌ غير موجود فكان كلُّ إنشاءٍ يُرفض.)
    // الاتصال بدور postgres (SUPABASE_DB_URL) فيحقّ له التنفيذ؛ المعرّف معاملٌ مُمرَّر.
    async function ownerClinics(): Promise<string[]> {
      const rows = await sql`
        select app_private.clinic_names_full(${caller.id}::uuid) as names`;
      const raw = rows[0]?.names;
      if (!Array.isArray(raw)) return [];
      return raw.map((c: unknown) => String(c).trim()).filter((c: string) => c);
    }

    async function validateClinics(list: string[]): Promise<string[]> {
      const known = new Set(await ownerClinics());
      for (const c of list) if (!known.has(c)) throw new ApiError("invalid_clinics");
      return list;
    }

    // عضوٌ تابعٌ لمستأجر المنادي — وإلا not_found (لا نكشف وجود غيره).
    async function ownMember(userId: unknown) {
      if (typeof userId !== "string" || !UUID_RE.test(userId)) {
        throw new ApiError("bad_request");
      }
      const r = await sql`
        select user_id, tenant_id, role, label, active, revoked_at, epoch
          from app_private.tenant_members
         where user_id = ${userId} and tenant_id = ${caller.id} limit 1`;
      if (r.length === 0) throw new ApiError("not_found");
      return r[0];
    }

    // إدخال صفّ تدقيق في admin_audit (الأعمدة مُتحقَّقة قراءةً من الكتالوج:
    // actor, actor_email, action, target_user, target_email, detail). أفضل جهد:
    // فشل التدقيق لا يُفشل العملية.
    async function audit(
      act: string,
      targetUser: string | null,
      targetEmail: string | null,
      detail: { [key: string]: JsonValue },
    ) {
      try {
        await sql`
          insert into public.admin_audit (actor, actor_email, action, target_user, target_email, detail)
          values (${caller.id}, ${caller.email ?? null}, ${"clinic_accounts." + act},
                  ${targetUser}, ${targetEmail}, ${sql.json(detail)})`;
      } catch (e) {
        console.error("admin_audit insert failed", String(e));
      }
    }

    async function memberView(userId: string) {
      const r = await sql`
        select m.user_id, u.email, m.label, m.role, m.active, m.revoked_at, m.permissions,
               m.last_renewed_at, m.created_at,
               coalesce((select array_agg(c.clinic_id order by c.clinic_id)
                           from app_private.member_clinics c
                          where c.user_id = m.user_id), '{}') as clinics
          from app_private.tenant_members m
          join auth.users u on u.id = m.user_id
         where m.user_id = ${userId} and m.tenant_id = ${caller.id}`;
      return r[0] ?? null;
    }

    switch (action) {
      // ── list ──────────────────────────────────────────────────────────
      case "list": {
        const rows = await sql`
          select m.user_id, u.email, m.label, m.role, m.active, m.revoked_at, m.permissions,
                 m.last_renewed_at, m.created_at,
                 coalesce((select array_agg(c.clinic_id order by c.clinic_id)
                             from app_private.member_clinics c
                            where c.user_id = m.user_id), '{}') as clinics
            from app_private.tenant_members m
            join auth.users u on u.id = m.user_id
           where m.tenant_id = ${caller.id}
           order by m.created_at`;
        return json({ ok: true, members: rows });
      }

      // ── create ────────────────────────────────────────────────────────
      case "create": {
        const email = String(body.email ?? "").trim().toLowerCase();
        const password = String(body.password ?? "");
        const label = String(body.label ?? "").trim();
        const role = String(body.role ?? "");
        if (!EMAIL_RE.test(email)) throw new ApiError("invalid_email");
        if (password.length < 8) throw new ApiError("weak_password");
        if (!label) throw new ApiError("bad_request");
        if (role !== "admin" && role !== "clinic") throw new ApiError("invalid_role");
        // admin = كل العيادات ⇒ لا صفوف member_clinics له. clinic ⇒ واحدة فأكثر.
        let clinics: string[] = [];
        if (role === "clinic") {
          clinics = asClinicList(body.clinics);
          if (clinics.length === 0) throw new ApiError("clinics_required");
          await validateClinics(clinics);
        }

        const { data: created, error: cerr } = await admin.auth.admin.createUser({
          email,
          password,
          email_confirm: true,
        });
        if (cerr || !created?.user) {
          const msg = String(cerr?.message ?? "").toLowerCase();
          if (msg.includes("already") || msg.includes("registered") ||
              (cerr as { status?: number } | null)?.status === 422) {
            throw new ApiError("email_exists");
          }
          if (msg.includes("password")) throw new ApiError("weak_password");
          throw new ApiError("server_error");
        }
        const newId = created.user.id;
        try {
          await sql.begin(async (tx) => {
            await tx`
              insert into app_private.tenant_members
                (user_id, tenant_id, role, label, active, last_renewed_at, created_by)
              values (${newId}, ${caller.id}, ${role}, ${label}, true, now(), ${caller.id})`;
            for (const c of clinics) {
              await tx`
                insert into app_private.member_clinics (user_id, clinic_id)
                values (${newId}, ${c})`;
            }
          });
        } catch (e) {
          // تراجع: لا مستخدم يتيم بلا عضوية.
          await admin.auth.admin.deleteUser(newId).catch(() => {});
          console.error("create member failed", String(e));
          throw new ApiError("server_error");
        }
        await audit("create", newId, email, { role, label, clinics });
        return json({ ok: true, member: await memberView(newId) });
      }

      // ── update_clinics ────────────────────────────────────────────────
      case "update_clinics": {
        const m = await ownMember(body.user_id);
        if (m.role !== "clinic") throw new ApiError("invalid_role"); // admin = كل العيادات
        const clinics = asClinicList(body.clinics);
        if (clinics.length === 0) throw new ApiError("clinics_required");
        await validateClinics(clinics);
        await sql.begin(async (tx) => {
          await tx`delete from app_private.member_clinics where user_id = ${m.user_id}`;
          for (const c of clinics) {
            await tx`
              insert into app_private.member_clinics (user_id, clinic_id)
              values (${m.user_id}, ${c})`;
          }
          await tx`update app_private.tenant_members set epoch = epoch + 1
                    where user_id = ${m.user_id} and tenant_id = ${caller.id}`;
        });
        await audit("update_clinics", m.user_id, null, { clinics });
        return json({ ok: true, member: await memberView(m.user_id) });
      }

      case "update_permissions": {
        const m = await ownMember(body.user_id);
        if (m.role !== "clinic") throw new ApiError("invalid_role");
        const permissions = normalizeClinicPermissions(body.permissions);
        await updateMemberPermissionsWithEpoch(
          async (work) =>
            await sql.begin((tx) =>
              work((strings, ...values) => tx(strings, ...values))
            ),
          m.user_id,
          caller.id,
          permissions,
        );
        await audit("update_permissions", m.user_id, null, { permissions });
        return json({ ok: true, member: await memberView(m.user_id) });
      }

      // ── revoke ────────────────────────────────────────────────────────
      case "revoke": {
        const m = await ownMember(body.user_id);
        // ① الخادم يقرأ العضوية حياً: بعد هذا السطر يتوقف الوصول للبيانات.
        await sql`
          update app_private.tenant_members
             set active = false, revoked_at = now(), epoch = epoch + 1
           where user_id = ${m.user_id} and tenant_id = ${caller.id}`;
        // ② حظر مستخدم Auth (لا دخولَ جديد ولا تجديد رمز).
        const { error: berr } = await admin.auth.admin.updateUserById(
          m.user_id,
          { ban_duration: LONG_BAN },
        );
        if (berr) console.error("ban failed", berr.message);
        // ③ إنهاء الجلسات القائمة (يحذف refresh_tokens تباعاً بالـcascade).
        try {
          await sql`delete from auth.sessions where user_id = ${m.user_id}`;
        } catch (e) {
          console.error("sign-out sessions failed", String(e));
        }
        await audit("revoke", m.user_id, null, { label: m.label });
        return json({ ok: true, member: await memberView(m.user_id), banned: !berr });
      }

      // ── reactivate ────────────────────────────────────────────────────
      case "reactivate": {
        const m = await ownMember(body.user_id);
        const { error: uerr2 } = await admin.auth.admin.updateUserById(
          m.user_id,
          { ban_duration: "none" },
        );
        if (uerr2) throw new ApiError("server_error");
        await sql`
          update app_private.tenant_members
             set active = true, revoked_at = null, epoch = epoch + 1,
                 last_renewed_at = now()
           where user_id = ${m.user_id} and tenant_id = ${caller.id}`;
        await audit("reactivate", m.user_id, null, { label: m.label });
        return json({ ok: true, member: await memberView(m.user_id) });
      }

      // ── reset_password ────────────────────────────────────────────────
      case "reset_password": {
        const m = await ownMember(body.user_id);
        const password = String(body.password ?? "");
        if (password.length < 8) throw new ApiError("weak_password");
        const { error: perr } = await admin.auth.admin.updateUserById(m.user_id, {
          password,
        });
        if (perr) throw new ApiError("server_error");
        await audit("reset_password", m.user_id, null, { label: m.label });
        return json({ ok: true });
      }

      default:
        return fail("bad_request");
    }
  } catch (e) {
    if (e instanceof ApiError) return fail(e.code);
    console.error("clinic-accounts error", String(e));
    return fail("server_error");
  } finally {
    await sql.end({ timeout: 2 }).catch(() => {});
  }
});
