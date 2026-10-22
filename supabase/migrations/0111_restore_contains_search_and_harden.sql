-- ============================================================================
--  0111 — إرجاعُ search_patients_paged إلى «الاحتواء» + تقسيةُ صلاحيات التنفيذ
--         مسودّة، **لم تُطبَّق**
-- ============================================================================
--
--  ## (أ) لماذا الإرجاع
--  الجسمُ الحيُّ اليوم لـ search_patients_paged جاء من 0107 الفرعية (لا من
--  main): **بادئةٌ فقط** على norm_name، و`p_kind` مُهمَل، ومحارفُ LIKE غيرُ
--  مُهرَّبة. ونسخةُ الإنتاج 2416 (main) تبني عليه «عرض المزيد» من الخادم
--  بتصنيفٍ محليٍّ للنوع (name/phone/file) — فمريضٌ اسمُه «سالم أحمد» لا يظهر
--  لمن كتب «أحمد»، و«%» أو «_» في الاستعلام نمطٌ لا حرف.
--
--  ⇒ يعود سلوكُ 0102 حرفياً **مع التطبيع**:
--    • name  : احتواءُ norm_name(الاسم) لـ norm_name(الاستعلام) — مُهرَّباً.
--    • phone : تطابقُ norm_phone التامّ (كما 0102، يخدمه idx_sync_rows_patient_phone).
--    • file  : بادئةُ upper(file_code) — مُهرَّبة.
--    • p_kind مُحترَم من جديد · keyset على id · السقف 1..50 · التوقيعُ ونوعُ
--      الإرجاع (SETOF sync_rows) كما هما ⇒ لا تغييرَ على العميل 2416.
--
--  ## (ب) التقسية
--  دوالُّ حيّةٌ ما زال PUBLIC (ومنه anon) يملك تنفيذَها. تُسحب من public و anon،
--  و**يُحفظ وصولُ authenticated كما هو حرفياً**: إن كان authenticated يملك
--  التنفيذَ قبل السحب (صراحةً أو عبر PUBLIC) يُمنح صراحةً بعده — فلا يتعطّل
--  مسارٌ يعمل اليوم (norm_name/norm_phone تُنادى من دوالَّ INVOKER باسم
--  المستخدم، fetch_entity_month يناديها التطبيق). ومن لم يكن يملكه لا يُمنحه.
--  كلُّ ذلك مشروطٌ بوجود الدالة (to_regprocedure / pg_proc) — لا خطأ عند الغياب.
--  الدوالُّ المُحفِّزة (sync_profile_from_auth) لا تحتاج EXECUTE عند الإطلاق.
-- ============================================================================

-- ── (أ) search_patients_paged — التوقيعُ نفسُه ─────────────────────────────
create or replace function public.search_patients_paged(
  p_q text,
  p_kind text,
  p_after_id text default null,
  p_limit integer default 25
)
returns setof public.sync_rows
language sql
stable
security invoker
set search_path = public, extensions, pg_temp
as $function$
  with q as (
    select
      public.norm_name(p_q)                    as nq,
      nullif(public.norm_phone(p_q), '')       as dq,
      upper(btrim(coalesce(p_q, '')))          as cq
  ),
  qq as (
    select
      nq, dq, cq,
      replace(replace(replace(nq, '\', '\\'), '%', '\%'), '_', '\_') as nq_esc,
      replace(replace(replace(cq, '\', '\\'), '%', '\%'), '_', '\_') as cq_esc
    from q
  )
  select s.*
  from public.sync_rows s, qq
  where s.user_id = auth.uid()
    and s.entity = 'patients'
    and s._deleted = false
    and (p_after_id is null or s.id > p_after_id)
    and (
      (p_kind = 'phone'
         and qq.dq is not null
         and public.norm_phone(s.payload->>'phone') = qq.dq)
      or
      (p_kind = 'file'
         and qq.cq <> ''
         and upper(coalesce(s.payload->>'file_code', ''))
             like qq.cq_esc || '%' escape '\')
      or
      (p_kind = 'name'
         and qq.nq <> ''
         and public.norm_name(s.payload->>'name')
             like '%' || qq.nq_esc || '%' escape '\')
    )
  order by s.id
  limit greatest(1, least(coalesce(p_limit, 25), 50));
$function$;

revoke all on function public.search_patients_paged(text, text, text, integer)
  from public, anon;
grant execute on function public.search_patients_paged(text, text, text, integer)
  to authenticated;

-- ── (ب) التقسية: سحبٌ من public/anon مع حفظ authenticated كما هو ─────────
--
--  (١) توقيعاتٌ بعينها (to_regprocedure).
do $do$
declare
  sig text;
  oid_ regprocedure;
  had_auth boolean;
  had_srv boolean;
begin
  foreach sig in array array[
    'public.fetch_patient_history(text,integer)',  -- النسخةُ الثانية (القديمة)
    'public.norm_name(text)',
    'public.norm_phone(text)',
    'public.admin_user_row(uuid)'
  ] loop
    oid_ := to_regprocedure(sig);
    if oid_ is null then
      continue; -- غائبةٌ ⇒ لا شيء.
    end if;
    had_auth := has_function_privilege('authenticated', oid_, 'EXECUTE');
    -- مراجعة wave A: service_role يُحفظ وصولُه أيضاً (قد يكون عبر PUBLIC وحدَه).
    had_srv := case
      when exists (select 1 from pg_roles where rolname = 'service_role')
        then has_function_privilege('service_role', oid_, 'EXECUTE')
      else false
    end;
    execute format('revoke execute on function %s from public, anon', oid_);
    if had_auth then
      execute format('grant execute on function %s to authenticated', oid_);
    end if;
    if had_srv then
      execute format('grant execute on function %s to service_role', oid_);
    end if;
  end loop;
end
$do$;

--  (٢) بالأسماء — كلُّ النسخ (overloads) الموجودة في public، أيّاً كان توقيعُها.
do $do$
declare
  r record;
  had_auth boolean;
  had_srv boolean;
begin
  for r in
    select p.oid,
           format('%I.%I(%s)', n.nspname, p.proname,
                  pg_get_function_identity_arguments(p.oid)) as sig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname = any (array[
        'fetch_entity_month',
        'get_monthly_summary',
        'find_duplicate_phones',
        'search_patient_by_name',
        'search_debts_by_name',
        'clinics_enforcement_on',
        'sync_profile_from_auth'
      ])
  loop
    had_auth := has_function_privilege('authenticated', r.oid, 'EXECUTE');
    -- مراجعة wave A: service_role يُحفظ وصولُه أيضاً (قد يكون عبر PUBLIC وحدَه).
    had_srv := case
      when exists (select 1 from pg_roles where rolname = 'service_role')
        then has_function_privilege('service_role', r.oid, 'EXECUTE')
      else false
    end;
    execute format('revoke execute on function %s from public, anon', r.sig);
    if had_auth then
      execute format('grant execute on function %s to authenticated', r.sig);
    end if;
    if had_srv then
      execute format('grant execute on function %s to service_role', r.sig);
    end if;
  end loop;
end
$do$;

--  تحقّقٌ بعد التطبيق (قراءةٌ فقط):
--   select p.proname, pg_get_function_identity_arguments(p.oid),
--          has_function_privilege('anon', p.oid, 'EXECUTE') as anon_exec,
--          has_function_privilege('authenticated', p.oid, 'EXECUTE') as auth_exec
--   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--   where n.nspname = 'public' and p.proname in (...);
--   ⇒ anon_exec = false للجميع، و auth_exec كما كان قبل الهجرة.
