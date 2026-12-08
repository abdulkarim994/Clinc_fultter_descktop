# clinic-accounts (Edge Function)

إدارة «حسابات العيادات» (أعضاء المستأجر) — **للمالك وحده**. يستدعيها التطبيق
من إعدادات ← «حسابات العيادات» على
`${SUPABASE_URL}/functions/v1/clinic-accounts` برمز وصول المالك.

> ⚠️ **لم تُنشر ولم تُنفَّذ أي خطوة هنا.** هذا الملف خطوات النشر فقط.

## المتطلبات قبل النشر
1. **تطبيق الهجرات 0120–0124** على قاعدة البيانات (ملفات وكيلٍ آخر): جداول
   `app_private.tenant_members` و`member_clinics` و`isolation_config` ودوال
   `my_membership/renew_membership` وسياسات RLS ودوال المزامنة.
   بدونها تفشل الدالة (`server_error`) لأن الجداول غير موجودة.
2. جدول `public.admin_audit` موجود (تحقّقنا من أعمدته قراءةً فقط:
   `actor, actor_email, action, target_user, target_email, detail, created_at`).
   إدخال التدقيق أفضلُ جهد — فشله لا يُفشل العملية.
3. لإصدار الصلاحيات الجديد، اختبر ثم طبّق الهجرات `0142` ثم `0143`
   ثم `0144` بالترتيب. تتطلب `0143` تعريفات الدوال السابقة المتوافقة مع
   كتالوج الإنتاج؛ قارنها في بيئة تجريبية قبل الترقية. كل صلاحيات القراءة
   لحسابات العيادات تبدأ مغلقة، ويضبطها المالك من الإعدادات.

## الأسرار (لا تُوضع في المستودع ولا في التطبيق)
Supabase يحقن تلقائياً داخل Edge Functions:
`SUPABASE_URL` · `SUPABASE_SERVICE_ROLE_KEY` · `SUPABASE_DB_URL`.
لا شيء يلزم ضبطه يدوياً. **مفتاح service-role يُقرأ من البيئة فقط.**

## النشر
```bash
# من جذر المستودع (يلزم supabase CLI وتسجيل الدخول: supabase login)
supabase link --project-ref <PROJECT_REF>

# نشر الدالة. نُبقي التحقق من JWT مفعّلاً (الافتراضي) — لا تستعمل --no-verify-jwt.
supabase functions deploy clinic-accounts --project-ref <PROJECT_REF>
```
الدالة تتحقق من JWT المنادي بنفسها أيضاً (`auth.getUser`) وتتأكد أنه مالك.

## اختبار سريع بعد النشر (بحساب المالك)
```bash
curl -s -X POST "$SUPABASE_URL/functions/v1/clinic-accounts" \
  -H "apikey: $ANON_KEY" -H "Authorization: Bearer $OWNER_ACCESS_TOKEN" \
  -H "Content-Type: application/json" -d '{"action":"list"}'
# المتوقع: {"ok":true,"members":[]}
# وبرمز عضو: {"ok":false,"error":"forbidden_not_owner",...} (HTTP 403)
```

## الأفعال
| action | الجسم | ملاحظات |
|---|---|---|
| `list` | — | أعضاء مستأجر المنادي مع البريد والعيادات |
| `create` | `email, password(≥8), label, role('admin'\|'clinic'), clinics[]` | `email_confirm:true`. دور clinic يلزمه ≥1 عيادة، وتُتحقق من `app.config.clinics` للمالك. admin = كل العيادات (بلا صفوف member_clinics). تراجعٌ تلقائي يحذف المستخدم إن فشل إدخال العضوية |
| `update_clinics` | `user_id, clinics[]` | لدور clinic فقط؛ استبدالٌ ذرّي |
| `update_permissions` | `user_id, permissions` | للمالك ولعضو clinic تابع له فقط؛ تحديث الأعلام وزيادة epoch في معاملة واحدة |
| `revoke` | `user_id` | `active=false, revoked_at=now(), epoch+1` ثم حظر Auth (`ban_duration` طويل) ثم حذف `auth.sessions` |
| `reactivate` | `user_id` | رفع الحظر ثم `active=true, revoked_at=null, epoch+1, last_renewed_at=now()` |
| `reset_password` | `user_id, password(≥8)` | عبر `auth.admin.updateUserById` |

الأخطاء: `{ok:false, error:<code>, message:<عربي>}` برموز:
`unauthorized(401) forbidden_not_owner(403) bad_request invalid_email weak_password invalid_role clinics_required invalid_clinics(400) email_exists(409) not_found(404) server_error(500)`.

## ملاحظات تصميم
- مخطط `app_private` غير مكشوف عبر PostgREST عمداً، لذلك تستعمل الدالة
  اتصال Postgres المباشر (`SUPABASE_DB_URL`) لجداوله، وsupabase-js لـAuth.
- كل فعلٍ على عضو يشترط `tenant_id = المنادي` (لا يلمس أعضاء مالكٍ آخر).
- الإيقاف يعمل بثلاث طبقات: RLS الحي (فوراً) + حظر Auth + قتل الجلسات؛ والجهاز
  يكتشفه عبر `membership_revoked` من `pull_changes`.
- `permissions` يقبل فقط `patients_records`, `xrays`, `finance`, `inventory`
  بقيم Boolean، وتعيده أفعال القائمة والإنشاء. الأشعة مغلقة حتى تأمين عامل
  R2 الخارجي، والمخزون غير متاح لأن هذه النسخة لا تحتوي وحدة مخزون.
- قراءة الأقسام الأخرى مستقلة؛ حقول المال تُحذف من الاستجابات عند إغلاق
  المالية. المواعيد والدور يسمحان للعيادة بالإضافة والتعديل دون الحذف.
- العضو يتبع اشتراك صاحب المركز. صلاحية العرض المحلية للأقسام الحساسة
  تحتاج تجديداً عبر الإنترنت بعد إعادة التشغيل أو مرور 15 دقيقة.

خطوات تنبيهات أندرويد وأسرار الخادم في
[booking-push-sender](../booking-push-sender/README.md).

## الرجوع
`supabase functions delete clinic-accounts --project-ref <PROJECT_REF>`
(لا يمسّ أي بيانات؛ الأعضاء القائمون يبقون يعملون حتى يُوقفوا يدوياً).
