-- ============================================================================
--  0123 — عزل العيادات على الخادم: دوالُّ المزامنة (pull_changes / apply_changes)
--  ⚠️ مسودّة — **غير مطبَّقة**. تعتمد على 0120 (my_tenant/my_clinics/can_see_row/
--  can_write_row) و0122 (سياسات RLS). تُطبَّق مع 0124 كوحدةٍ واحدة.
-- ============================================================================
--
--  المبدأ: مالكٌ بلا أعضاء ⇒ my_tenant() = auth.uid() و my_clinics() = NULL ⇒ كلُّ
--  فرعٍ جديدٍ هنا يُقصَّر (short-circuit) ويبقى السلوكُ كما كان حرفياً، باستثناءٍ
--  واحدٍ موثَّق: أفقُ pull_changes يتجاهل الأجهزةَ الخاملة > 30 يوماً (بطلب المالك).
--
--  محتوى الملف:
--   ١) app_private.stored_clinic_of / stored_row_hidden  (DEFINER — قراءةُ الصفِّ
--      المخزون الذي تُخفيه RLS عن العضو، مقيَّدةٌ بمستأجر المستدعي).
--   ٢) app_private.clinic_names_full  (DEFINER، بلا منحٍ لأحد — للدوالّ DEFINER فقط)
--      و public.clinic_names (بقيد: العضو يرى أسماءَ عياداته فقط) و clinic_readonly_set
--      (يقرأ القائمةَ الكاملة: حارسُ الاشتراك مستقلٌّ عن عزل العضو).
--   ٣) app_private.assert_self_or_admin: يقبل الآن «الهدفُ = مستأجري» (الاشتراكُ
--      للمستأجر لا للعضو) · app_private.assert_write_licensed (محفِّز الجملة):
--      المستأجر بدل auth.uid().
--   ٤) public.pull_changes (DEFINER) · public.apply_changes (INVOKER).
-- ============================================================================

-- ── ١) مساعداتُ الصفّ المخزون ───────────────────────────────────────────────
create or replace function app_private.stored_clinic_of(
  p_tenant uuid, p_entity text, p_id text)
returns text
language sql
stable
security definer
set search_path = public, app_private, pg_temp
as $function$
  -- لا تُرجِع شيئاً إلا لمستأجر المستدعي نفسِه (لا تسريبَ عبر uuid يختاره العميل).
  select s.clinic_id
    from public.sync_rows s
   where p_tenant is not null
     and p_tenant = (select app_private.my_tenant())
     and s.user_id = p_tenant and s.entity = p_entity and s.id = p_id
$function$;

create or replace function app_private.stored_row_hidden(
  p_tenant uuid, p_entity text, p_id text)
returns boolean
language sql
stable
security definer
set search_path = public, app_private, pg_temp
as $function$
  -- صحيحٌ فقط إن وُجد الصفُّ **ولا يراه** المستدعي (RLS ستُخفيه ⇒ نرفض العمليةَ
  -- بدل أن تنفجر الدفعةُ بخطأ RLS عند ON CONFLICT DO UPDATE).
  select exists (
    select 1 from public.sync_rows s
     where p_tenant is not null
       and p_tenant = (select app_private.my_tenant())
       and s.user_id = p_tenant and s.entity = p_entity and s.id = p_id
       and not app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
$function$;

revoke all on function app_private.stored_clinic_of(uuid, text, text) from public, anon;
revoke all on function app_private.stored_row_hidden(uuid, text, text) from public, anon;
grant execute on function app_private.stored_clinic_of(uuid, text, text) to authenticated;
grant execute on function app_private.stored_row_hidden(uuid, text, text) to authenticated;

-- ── ٢) أسماءُ العيادات ─────────────────────────────────────────────────────
-- الجسمُ الأصليُّ لـ clinic_names صار clinic_names_full (بلا فحص مستدعٍ، ولا منحَ
-- تنفيذٍ لأحد: لا تُنادى إلا من دوالَّ DEFINER مملوكةٍ لـ postgres).
CREATE OR REPLACE FUNCTION app_private.clinic_names_full(p_uid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$ declare v_out jsonb; begin   if p_uid is null then raise exception 'clinic_names: missing user' using errcode='22023'; end if;   v_out := (
  with blob as (
    select distinct trim(both from e.value #>> '{}') as name
      from public.sync_rows s,
           jsonb_array_elements(
             case when jsonb_typeof(s.payload->'value'->'clinics') = 'array'
                  then s.payload->'value'->'clinics'
                  else '[]'::jsonb end
           ) e
     where s.user_id = p_uid and s.entity = 'settings' and s.id = 'app.config'
       and coalesce(s._deleted, false) = false
       and trim(both from e.value #>> '{}') <> ''
  ),
  items as (
    select substr(s.id, char_length('cfg:l:clinics:') + 1) as slug,
           coalesce(s._deleted, false) as dead,
           nullif(trim(both from s.payload->'value'->>'v'), '') as name
      from public.sync_rows s
     where s.user_id = p_uid and s.entity = 'settings'
       and s.id like 'cfg:l:clinics:%'
  ),
  live as (
    select distinct name from items where not dead and name is not null
  ),
  survivors as (
    -- اسمٌ من الكتلة يسقط إن غطّاه صفُّ عنصرٍ بنفس السلاج (حي أو شاهدة):
    -- الحي يعوّضه (يظهر عبر live)، والشاهدة حذفٌ صريح له.
    select b.name from blob b
     where not exists (
       select 1 from items i
        where i.slug = replace(replace(replace(b.name, '~', '~0'),
                                       '.', '~1'), ':', '~2')
     )
  )
  select coalesce(
    (select jsonb_agg(name order by name)
       from (select name from survivors union select name from live) t),
    '[]'::jsonb
  )); return v_out; end; $function$;

revoke all on function app_private.clinic_names_full(uuid) from public, anon, authenticated;

create or replace function public.clinic_names(p_uid uuid)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare
  v_caller uuid   := (select auth.uid());
  v_tenant uuid   := (select app_private.my_tenant());
  v_my     text[] := (select app_private.my_clinics());
  v_out    jsonb;
begin
  if p_uid is null then raise exception 'clinic_names: missing user' using errcode='22023'; end if;
  -- المستدعي هو الهدف، أو الهدفُ مستأجرُه (عضو)، أو مسؤولٌ موثَّق.
  if v_caller is not null and p_uid <> v_caller
     and p_uid is distinct from v_tenant and not public.is_admin() then
    raise exception 'clinic_names: forbidden' using errcode='42501';
  end if;
  v_out := app_private.clinic_names_full(p_uid);
  -- قرار ٧: العضوُ المقيَّد يرى أسماءَ عياداته فقط (المالك/الإدارة: v_my = NULL ⇒ الكلّ).
  if v_my is not null and p_uid is not distinct from v_tenant then
    select coalesce(jsonb_agg(e.value order by e.value #>> '{}'), '[]'::jsonb)
      into v_out
      from jsonb_array_elements(v_out) e
     where exists (select 1 from unnest(v_my) c
                    where trim(both from c) = trim(both from e.value #>> '{}'));
  end if;
  return v_out;
end;
$function$;

-- حارسُ الاشتراك (clinic_readonly_set) مستقلٌّ عن عزل العضو: يقرأ القائمةَ الكاملةَ للمستأجر.
CREATE OR REPLACE FUNCTION public.clinic_readonly_set(p_uid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_enf    boolean;
  v_max    int;
  v_active jsonb;
  v_all    jsonb;
  v_ro     jsonb;
  v_feat   jsonb;
begin
  perform app_private.assert_self_or_admin(p_uid);

  v_enf := coalesce(
    (select (value ->> 'enforce_clinics')::boolean
       from app_private.config where key = 'gate'), false);
  v_feat := public.effective_features(p_uid);
  v_max := nullif(v_feat ->> 'max_clinics', '')::int;
  v_active := v_feat -> 'active_clinics';

  if not v_enf or v_max is null or v_max <= 0
     or v_active is null or jsonb_typeof(v_active) <> 'array'
     or jsonb_array_length(v_active) = 0
     or jsonb_array_length(v_active) > v_max then
    return null;
  end if;

  v_all := app_private.clinic_names_full(p_uid);   -- م193: التجميعُ الكامل (حارسُ الاشتراك يرى الكلَّ ولو كان المستدعي عضواً مقيَّداً)

  if v_all is null or jsonb_array_length(v_all) <= v_max then
    return null;
  end if;

  select jsonb_agg(t.v) into v_ro
    from (
      select e.value #>> '{}' as v
        from jsonb_array_elements(v_all) e
       where not exists (
         select 1 from jsonb_array_elements(v_active) a
          where trim(both from a.value #>> '{}') = trim(both from e.value #>> '{}')
       )
    ) t;
  return v_ro;
end;
$function$;

-- ── ٣) الاشتراكُ للمستأجر ──────────────────────────────────────────────────
-- (يُستدعى من license_allows_sync / effective_features / clinics_guard /
--  clinic_readonly_set بمعرّف المستأجر. المالك: my_tenant() = auth.uid() ⇒ لا تغيير.)
CREATE OR REPLACE FUNCTION app_private.assert_self_or_admin(p_user uuid)
 RETURNS void
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_claims text := current_setting('request.jwt.claims', true);
begin
  if v_claims is null or v_claims = '' then
    return;                                    -- اتصالٌ مباشرٌ بالقاعدة
  end if;
  if coalesce((v_claims::jsonb ->> 'role') = 'service_role', false) then
    return;                                    -- دورُ الخدمة
  end if;
  if p_user is not null
     and coalesce(p_user = (select auth.uid()), false) then
    return;                                    -- الهدفُ هو المستدعي
  end if;
  if p_user is not null
     and coalesce(p_user = (select app_private.my_tenant()), false) then
    return;                                    -- الهدفُ هو مستأجرُ المستدعي (عضوُ عيادة)
  end if;
  if public.is_admin() then
    return;                                    -- مسؤولٌ موثَّق (admins.user_id)
  end if;
  raise exception 'forbidden: helper target is not the caller'
    using errcode = '42501';
end;
$function$;

-- محفِّزُ الجملة: الاشتراكُ يُقاس على المستأجر. (محفِّزا seq/grace_row الصفِّيّان يستعملان
-- NEW.user_id أو لا شيء ⇒ لا تعديل.)
CREATE OR REPLACE FUNCTION app_private.assert_write_licensed()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_claims text := current_setting('request.jwt.claims', true);
  v_uid    uuid;
  v_grace  int;
  v_exp    timestamptz;
begin
  -- م374 — الحكمُ يُكتب في **كلِّ** مسارٍ (ولو المعفى) كي لا تتسرّب قيمةٌ
  -- قديمةٌ من جملةٍ سابقةٍ في المعاملة نفسِها.
  perform set_config('app_private.write_gate', 'ok', true);

  if v_claims is null or v_claims = '' then
    return null;                                  -- اتصالٌ مباشرٌ بالقاعدة
  end if;
  if coalesce((v_claims::jsonb ->> 'role') = 'service_role', false) then
    return null;                                  -- دورُ الخدمة
  end if;
  v_uid := (select app_private.my_tenant());   -- المستأجر (المالك: auth.uid() نفسُه)
  if v_uid is null then
    if (select auth.uid()) is null then
      raise exception 'not authenticated' using errcode = '28000';
    end if;
    raise exception 'membership_revoked' using errcode = '42501';
  end if;
  if public.is_admin() then
    return null;                                  -- مسؤولٌ موثّق
  end if;
  if public.license_allows_sync(v_uid) then
    return null;                                  -- اشتراكٌ سارٍ
  end if;

  -- م374 — منتهٍ: هل نحن داخل **نافذة الإتمام**؟
  -- طولُها من `app_private.config` مفتاح `gate` ⇒ `grace_write_days`
  -- (الغائبُ = 7؛ والصفرُ = **إطفاءُ طوارئٍ** يعيد السلوكَ القديم بلا DDL).
  v_grace := coalesce(
    (select (value ->> 'grace_write_days')::int
       from app_private.config where key = 'gate'), 7);
  if v_grace > 0 then
    select max(s.expires_at) into v_exp
      from public.subscriptions s where s.user_id = v_uid;
    if v_exp is not null
       and now() <= v_exp + make_interval(days => v_grace) then
      perform set_config('app_private.write_gate', 'grace', true);
      return null;                                -- المحفّزُ الصفّيُّ يحسم لكلِّ صفّ
    end if;
  end if;

  -- «حجبٌ بلا مخرجٍ ممنوع»: الرسالةُ تقول ما العمل، والقراءةُ **غيرُ
  --  ممنوعة** (تصديرُ بيانات المالك بعد الانتهاء باقٍ كما هو).
  raise exception 'subscription inactive: renew to sync (read/export remain available)'
    using errcode = '42501';
end;
$function$;

-- ── ٤) pull_changes (SECURITY DEFINER = تتجاوز RLS ⇒ الفلترةُ يدويةٌ هنا) ──
--  • عضوٌ سُحبت عضويتُه (my_tenant() NULL) ⇒ {"error":"membership_revoked","rows":[]...}
--    بالشكل نفسِه الذي يقرؤه المحلِّل (rows/safe/archive_horizon). «horizon» محذوف عمداً:
--    غيابُه يُبقي الضغطَ المحلّيَّ معطّلاً (فشلٌ آمن) و«safe» = p_lower فلا يتقدّم المؤشّر.
--  • الصفوف: user_id = المستأجر، و(my_clinics() NULL أو can_see_row) — قبل LIMIT.
--  • horizon: أدنى مؤشّر بين أجهزة **المستأجر** النشطة خلال 30 يوماً (الخاملُ لا يعطّل
--    تقدّمَ الأرشفة للأبد). ⚠ هذا الاستثناءُ الوحيد على «مطابقة المالك حرفياً».
create or replace function public.pull_changes(p_lower bigint DEFAULT 0, p_page_txid bigint DEFAULT NULL::bigint, p_page_seq bigint DEFAULT 0, p_upto bigint DEFAULT NULL::bigint, p_limit integer DEFAULT 500)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
DECLARE
  v_tenant  uuid;
  v_clinics text[];
  v_safe    bigint;
  v_rows    jsonb;
  v_hor     bigint;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'pull_changes: not authenticated'; END IF;
  v_tenant := app_private.my_tenant();
  IF v_tenant IS NULL THEN
    RETURN jsonb_build_object('error', 'membership_revoked', 'rows', '[]'::jsonb,
                              'safe', coalesce(p_lower, 0), 'archive_horizon', 0);
  END IF;
  v_clinics := app_private.my_clinics();
  v_safe := coalesce(p_upto, pg_snapshot_xmin(pg_current_snapshot())::text::bigint);
  SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.txid, t.server_seq), '[]'::jsonb)
    INTO v_rows
  FROM (
    SELECT * FROM sync_rows
    WHERE user_id = v_tenant AND txid >= p_lower AND txid < v_safe
      AND (p_page_txid IS NULL OR txid > p_page_txid
           OR (txid = p_page_txid AND server_seq > p_page_seq))
      AND (v_clinics IS NULL
           OR app_private.can_see_row(entity, id, clinic_id, payload))
    ORDER BY txid, server_seq
    LIMIT least(coalesce(p_limit, 500), 2000)
  ) t;
  SELECT max_archived_txid INTO v_hor FROM public.archive_horizon WHERE user_id = v_tenant;
  RETURN jsonb_build_object('rows', v_rows, 'safe', v_safe,
                            'archive_horizon', coalesce(v_hor, 0),
    'horizon', coalesce((select min(cursor_txid) from public.device_sync_state
                          where user_id = v_tenant
                            and last_seen_at > now() - interval '30 days'), 0));
END $function$;

-- ── ٥) apply_changes (SECURITY INVOKER — RLS تسري، والكتابة باسم المستأجر) ──
--  • v_tenant بدل auth.uid() في كلِّ استعلام (sync_rows/applied_ops/الاشتراك/الميزات).
--  • الترتيب لكلِّ عملية: [حارس العضوية الجديد] ⇒ حدّ العيادات ⇒ clinic_readonly (كما كان).
--  • يعتمد على سياسة applied_ops في 0122 (user_id = my_tenant()) — انظر CHANGES.md.
CREATE OR REPLACE FUNCTION public.apply_changes(ops jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
  v_tenant  uuid := app_private.my_tenant();          -- P10: المستأجر (المالك: auth.uid() نفسُه)
  v_is_mem  boolean := auth.uid() is distinct from app_private.my_tenant();  -- عضوٌ لا مالك
  v_wr      text;                                    -- P10: حكمُ can_write_row
  op        jsonb;
  v_opid    text; v_entity text; v_action text; v_id text; v_hlc text;
  v_payload jsonb; v_clinic text; v_origin text;
  cur       sync_rows%rowtype;
  fin       sync_rows%rowtype;
  did_apply boolean;
  v_feat    jsonb;   -- m220: plan features computed once per batch
  results   jsonb := '[]'::jsonb;
  v_cc      int;
  v_guard   jsonb;
  v_ro      jsonb;
  v_ro_done boolean := false;
  v_active  jsonb;
  v_op_cl   text;
  v_cur_cl  text;           -- B-05 (م367): عيادةُ الصفِّ المخزون
  v_max     int;             -- م193: حد العيادات لحارس صفوف العناصر
  v_names   jsonb;           -- م193: التجميع الكامل (كسول)
  v_cl_done boolean := false;    -- م204: حُسبت أرقام الدفعة؟
  v_cl_live_start int := 0;      -- م204: العدد الحي عند بدء الدفعة
  v_cl_batch_dels int := 0;      -- م204: شواهد عيادات هذه الدفعة (لصفوف حية)
  v_cl_batch_adds int := 0;      -- م204: إضافات هذه الدفعة (عدّاد جارٍ)
begin
  if auth.uid() is null then
    raise exception 'apply_changes: not authenticated';
  end if;

  -- P10 — عضويةٌ مسحوبة: كلُّ عمليةٍ تُرفض بعلامتها (لا استثناء ⇒ لا تعلق الدفعةُ في إعادة المحاولة).
  if v_tenant is null then
    for op in select value from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) as t(value) loop
      v_entity := op->>'entity';
      v_id     := coalesce(op->>'id', op->'row'->>'id');
      if v_entity is null or v_id is null then
        continue;
      end if;
      results := results || jsonb_build_object(
        'op_id', op->>'op_id', 'entity', v_entity, 'id', v_id,
        'rejected', 'membership_revoked');
    end loop;
    return jsonb_build_object('results', results, 'error', 'membership_revoked');
  end if;

  if not public.license_allows_sync(v_tenant) then
    raise exception 'license: subscription inactive — activate to sync'
      using errcode = 'P0001';
  end if;

  -- م204 — أرقامُ حارس العيادات تُحسب **قبل الحلقة**: بعد أول تطبيقٍ
  -- لشاهدةٍ يصير «الحيُّ الآن» ناقصاً والشاهدةُ المطبَّقة لا تستهدف صفاً
  -- حياً — فيختل الحساب (قيس: إعادةُ تسميةٍ رُفض نصفُها). هنا الصورةُ
  -- قبل أي تغيير: العددُ الحي، وشواهدُ هذه الدفعة المستهدفةُ صفوفاً حيّة.
  if exists (
    select 1 from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) c(op)
     where c.op->>'entity' = 'settings'
       and coalesce(c.op->>'id', c.op->'row'->>'id') like 'cfg:l:clinics:%'
  ) then
    v_names := public.clinic_names(v_tenant);
    v_cl_live_start := jsonb_array_length(v_names);
    -- ══ B-07 (م368) — رصيدُ الحذف يُحسب على **الأهداف المميَّزة** التي
    --  ستُحذف فعلاً، لا على عددِ الطلبات. كان `count(*)` يمنح رصيداً
    --  لطلبٍ مكرَّرٍ أو لعمليةٍ **مسجَّلةٍ سلفاً** في applied_ops (ستُتخطّى)،
    --  فتُقبل إضافاتٌ لا يعوّضها حذفٌ حقيقيٌّ ⇒ نموٌّ فوق السقف.
    --  المتبقّي الموثَّق: حذفٌ سيُرفض لاحقاً بمقارنة HLC ما زال يُحتسب —
    --  علاجُه يستلزم تقييمَ HLC لكلِّ عمليةٍ قبل الحلقة (تكرارُ منطق الدمج).
    select count(*) into v_cl_batch_dels
      from (
        select distinct coalesce(d.op->>'id', d.op->'row'->>'id') as target
          from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) d(op)
         where d.op->>'entity' = 'settings'
           and coalesce(d.op->>'action', 'upsert') = 'delete'
           and coalesce(d.op->>'id', d.op->'row'->>'id') like 'cfg:l:clinics:%'
           and not (
             d.op->>'op_id' is not null
             and exists (
               select 1 from applied_ops a
                where a.user_id = v_tenant and a.op_id = d.op->>'op_id')
           )
      ) t
     where exists (
       select 1 from sync_rows r
        where r.user_id = v_tenant and r.entity = 'settings'
          and r.id = t.target
          and coalesce(r._deleted, false) = false
     );
    v_cl_done := true;
  end if;

  for op in select value from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) as t(value) loop
    v_opid    := op->>'op_id';
    v_entity  := op->>'entity';
    v_action  := coalesce(op->>'action', 'upsert');
    v_payload := coalesce(op->'row', '{}'::jsonb);
    v_id      := coalesce(op->>'id',  v_payload->>'id');
    v_hlc     := coalesce(op->>'hlc', v_payload->>'_hlc');
    v_clinic  := v_payload->>'clinic_id';
    v_origin  := v_payload->>'_origin';

    if v_entity is null or v_id is null then
      continue;
    end if;

    -- ══ P10 — حارسُ العضوية (مستقلٌّ عن حارس الاشتراك clinic_readonly أدناه) ══
    --  رفضٌ **لهذه العملية وحدها**؛ لا تُسجَّل في applied_ops. للمالك (v_is_mem = false)
    --  يُتخطّى كلُّه فلا أثرَ ولا كلفة. الصفُّ المخزونُ الذي تُخفيه RLS عن العضو يُرفض
    --  هنا صراحةً — وإلا بدا «غيرَ موجود» فانفجرت الدفعةُ بخطأ RLS عند ON CONFLICT.
    if v_is_mem then
      if app_private.stored_row_hidden(v_tenant, v_entity, v_id) then
        v_wr := 'clinic_forbidden';
      else
        v_wr := app_private.can_write_row(
                  v_entity, v_id, nullif(v_clinic, ''),
                  nullif(app_private.stored_clinic_of(v_tenant, v_entity, v_id), ''));
      end if;
      if v_wr is not null then
        results := results || jsonb_build_object(
          'op_id', v_opid, 'entity', v_entity, 'id', v_id,
          'rejected', v_wr, 'clinic', nullif(v_clinic, ''));
        continue;
      end if;
    end if;

    -- حارس عدد العيادات على كتلة الإعدادات (كما في 0068).
    if v_entity = 'settings' and v_id = 'app.config' and v_action <> 'delete'
       and jsonb_typeof(v_payload->'value'->'clinics') = 'array' then
      v_cc := jsonb_array_length(v_payload->'value'->'clinics');
      if v_feat is null then v_feat := public.effective_features(v_tenant); end if;
      v_active := v_feat->'active_clinics';
      if v_active is not null and jsonb_typeof(v_active) = 'array'
         and jsonb_array_length(v_active) > 0
         and jsonb_array_length(v_active) <=
             coalesce(nullif(v_feat->>'max_clinics','')::int,
                      jsonb_array_length(v_active)) then
        null;
      else
        v_guard := public.clinics_guard(v_tenant, v_cc);
        if (v_guard->>'block')::boolean then
          raise exception 'clinics_over_limit: % of %',
            v_guard->>'count', v_guard->>'max' using errcode = 'P0001';
        end if;
      end if;
    end if;

    -- م193 — سدّ ثغرة العدّ: إدراج صفِّ عيادةٍ **جديد** (cfg:l:clinics:%)
    -- يُحتسب على الحدّ المجمّع.
    --
    -- م204 — إصلاحان جذريان كشفهما بلاغُ «إعادة التسمية لا تصل الكمبيوتر»
    -- (قِيس على حساب المالك: حدُّه 1 وأسماؤه الحيّة 5 والإنفاذ مفعَّل):
    --
    --  ١) **الحارس صار يعي الدفعة.** إعادةُ التسمية زوجان في دفعةٍ واحدة:
    --     شاهدةُ الاسم القديم + صفُّ الاسم الجديد. الحارسُ القديم رأى الصفَّ
    --     الجديد «إضافةَ عيادةٍ» فحسبها فوق الحدّ — فصارت إعادةُ التسمية
    --     **مستحيلةً** على أي حسابٍ بلغ حدَّه أو تجاوزه، مع أن قاعدة م192
    --     تحفظ العيادات الزائدة (قراءةً فقط) ولا تحذفها، وإعادةُ تسميتها
    --     مشروعةٌ لا تزيد العدد. الآن: حذفٌ مرافق في الدفعة نفسها يقابل
    --     الإضافة، والمعيارُ ألا يتجاوز العددُ الحيُّ بعد الدفعة
    --     greatest(الحدّ، العددَ الحيَّ قبلها) — فلا نموَّ فوق الحدّ،
    --     وحسابٌ متجاوزٌ موروث لا يُمنع من إعادة التسمية.
    --
    --  ٢) **رفضٌ للعملية وحدها لا استثناءٌ يقتل الدفعة.** الاستثناء كان
    --     يُفشل دفعةَ الدفع كلَّها — ومعها صفوفٌ لا علاقة لها — فتُعاد
    --     المحاولةُ ثم تُحجَر بعد ثماني مرات («عناصر تحتاج انتباهاً»)
    --     وتتوقف مزامنةُ التغيير كلياً. وهذا حرفياً ما أصاب حساب المالك.
    --     الآن يُعامل كالرفض القراءة-فقط: علامةٌ في النتائج، والعميل يحجر
    --     هذه العملية وحدها ويكمل الباقي.
    if v_entity = 'settings' and v_id like 'cfg:l:clinics:%'
       and v_action <> 'delete'
       and (v_payload->'value'->>'v') is not null then
      if not exists (
        select 1 from sync_rows r
         where r.user_id = v_tenant and r.entity = 'settings' and r.id = v_id
           and coalesce(r._deleted, false) = false
      ) then
        if v_feat is null then v_feat := public.effective_features(v_tenant); end if;
        v_max := nullif(v_feat->>'max_clinics', '')::int;
        if v_max is not null and v_max > 0
           and public.clinics_enforcement_on() then
          -- الأرقامُ محسوبةٌ قبل الحلقة (v_cl_done) — لقطةُ ما قبل الدفعة.
          -- اسمٌ قائمٌ فعلاً (اختلافُ ترميزٍ لا إضافة) لا يُحتسب.
          if not v_cl_done then
            v_names := public.clinic_names(v_tenant);
            v_cl_live_start := jsonb_array_length(v_names);
            v_cl_done := true;
          end if;
          if not exists (
               select 1 from jsonb_array_elements(v_names) n
                where trim(both from n.value #>> '{}') =
                      trim(both from v_payload->'value'->>'v')
             ) then
            v_cl_batch_adds := v_cl_batch_adds + 1;
            if v_cl_live_start + v_cl_batch_adds - v_cl_batch_dels >
               greatest(v_max, v_cl_live_start) then
              results := results || jsonb_build_object(
                'op_id', v_opid, 'entity', v_entity, 'id', v_id,
                'rejected', 'clinics_over_limit',
                'max', v_max, 'live', v_cl_live_start);
              continue;
            end if;
          end if;
        end if;
      end if;
    end if;

    -- م193 — عيادة قراءة-فقط: رفضٌ **لهذه العملية وحدها** بعلامةٍ في
    -- النتائج — لا استثناء يُسقط الدفعة. لا تُسجَّل في applied_ops فتُعاد
    -- محاولتها بعد ترقية الخطة أو تغيير النشطة (العميل يحجرها حتى ذلك).
    v_op_cl := coalesce(nullif(trim(both from v_payload->>'clinic'), ''),
                        nullif(trim(both from v_payload->>'clinic_id'), ''),
                        nullif(trim(both from v_clinic), ''));
    -- ══ B-05 (م367) — العيادةُ المحكومةُ هي عيادةُ **الصفِّ المخزون** وأيُّ
    --  وجهةٍ مقترحة، لا حقلَ الحمولة وحدَه. كان الحارسُ يُتخطّى كلَّه عند
    --  إغفال `clinic`/`clinic_id` من الحمولة (`if v_op_cl is not null`)،
    --  فصفُّ عيادةٍ مقيّدةٍ يصبح قابلاً للتعديل بحذف حقلٍ من الطلب.
    --  وإغفالُ الحقل **ليس إعفاءً**: يُقرأ الصفُّ القديمُ بأمانٍ ويُفحص.
    select * into cur from sync_rows
     where user_id = v_tenant and entity = v_entity and id = v_id;
    v_cur_cl := nullif(trim(both from cur.clinic_id), '');
    if v_entity <> 'settings' and (v_op_cl is not null or v_cur_cl is not null) then
      if not v_ro_done then
        v_ro := public.clinic_readonly_set(v_tenant);
        v_ro_done := true;
      end if;
      if v_ro is not null and (
           (v_op_cl is not null and exists (
              select 1 from jsonb_array_elements(v_ro) r
               where trim(both from r.value #>> '{}') = v_op_cl))
        or (v_cur_cl is not null and exists (
              select 1 from jsonb_array_elements(v_ro) r
               where trim(both from r.value #>> '{}') = v_cur_cl))
      ) then
        results := results || jsonb_build_object(
          'op_id', v_opid, 'entity', v_entity, 'id', v_id,
          'rejected', 'clinic_readonly',
          'clinic', coalesce(v_op_cl, v_cur_cl));
        continue;
      end if;
    end if;

    v_hlc := public.hlc_clamp_future(v_hlc);
    if v_payload ? '_hlc' then
      v_payload := jsonb_set(v_payload, '{_hlc}', to_jsonb(v_hlc));
    end if;

    if v_opid is not null and exists (select 1 from applied_ops where user_id = v_tenant and op_id = v_opid) then
      select * into fin from sync_rows where user_id = v_tenant and entity = v_entity and id = v_id;
      results := results || jsonb_build_object(
        'op_id', v_opid, 'entity', v_entity, 'id', v_id,
        'server_seq', fin.server_seq, 'applied_hlc', fin._hlc, 'skipped', true);
      continue;
    end if;

    select * into cur from sync_rows where user_id = v_tenant and entity = v_entity and id = v_id;
    did_apply := false;

    if not found
       or hlc_is_newer(v_hlc, cur._hlc)
       or (cur._hlc is distinct from public.hlc_clamp_future(cur._hlc)
           and v_hlc = public.hlc_clamp_future(v_hlc)) then
      insert into sync_rows (user_id, entity, id, payload, clinic_id, _hlc, _deleted, _origin)
      values (v_tenant, v_entity, v_id, v_payload, v_clinic, v_hlc, (v_action = 'delete'), v_origin)
      on conflict (user_id, entity, id) do update
        set payload   = excluded.payload,
            clinic_id = excluded.clinic_id,
            _hlc      = excluded._hlc,
            _deleted  = excluded._deleted,
            _origin   = excluded._origin;
      did_apply := true;
    end if;

    if v_opid is not null then
      insert into applied_ops (user_id, op_id) values (v_tenant, v_opid)
      on conflict (user_id, op_id) do nothing;
    end if;

    select * into fin from sync_rows where user_id = v_tenant and entity = v_entity and id = v_id;
    results := results || jsonb_build_object(
      'op_id', v_opid, 'entity', v_entity, 'id', v_id,
      'server_seq', fin.server_seq, 'applied_hlc', fin._hlc, 'applied', did_apply);
  end loop;

  return jsonb_build_object('results', results);
end;
$function$;
