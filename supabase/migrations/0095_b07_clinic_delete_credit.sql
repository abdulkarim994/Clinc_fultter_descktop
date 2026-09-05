-- ============================================================================
--  0095 — B-07: رصيدُ حذفِ العيادات على الأهداف المميَّزة التي تُحذف فعلاً
-- ============================================================================
--  المصدر: ملفُّ تسليم المالك الأمنيّ (2026-09-05)، البند B-07 (P2).
--  الجذر: `count(*)` على طلبات الحذف يمنح رصيداً لطلبٍ **مكرَّر** أو لعمليةٍ
--  **مسجَّلةٍ سلفاً** في applied_ops (ستُتخطّى في الحلقة) ⇒ تُقبل إضافةٌ لا
--  يعوّضها حذفٌ حقيقيٌّ فينمو العددُ فوق السقف `greatest(max_clinics, live_start)`.
--  الإصلاح: `distinct` على الهدف + استثناءُ العمليات المسجَّلة سلفاً + شرطُ
--  «الصفُّ حيٌّ» الباقي كما هو. والسقفُ المقصود لم يُمسّ.
--  المتبقّي الموثَّق: حذفٌ يُرفض لاحقاً بمقارنة HLC ما زال يُحتسب.
--  التراجع: إعادةُ apply_changes من migrations/0094 (نسخةُ ما قبل هذه).
begin;
CREATE OR REPLACE FUNCTION public.apply_changes(ops jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
  v_uid     uuid := auth.uid();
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
  if v_uid is null then
    raise exception 'apply_changes: not authenticated';
  end if;

  if not public.license_allows_sync(v_uid) then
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
    v_names := public.clinic_names(v_uid);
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
                where a.user_id = v_uid and a.op_id = d.op->>'op_id')
           )
      ) t
     where exists (
       select 1 from sync_rows r
        where r.user_id = v_uid and r.entity = 'settings'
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

    -- حارس عدد العيادات على كتلة الإعدادات (كما في 0068).
    if v_entity = 'settings' and v_id = 'app.config' and v_action <> 'delete'
       and jsonb_typeof(v_payload->'value'->'clinics') = 'array' then
      v_cc := jsonb_array_length(v_payload->'value'->'clinics');
      if v_feat is null then v_feat := public.effective_features(v_uid); end if;
      v_active := v_feat->'active_clinics';
      if v_active is not null and jsonb_typeof(v_active) = 'array'
         and jsonb_array_length(v_active) > 0
         and jsonb_array_length(v_active) <=
             coalesce(nullif(v_feat->>'max_clinics','')::int,
                      jsonb_array_length(v_active)) then
        null;
      else
        v_guard := public.clinics_guard(v_uid, v_cc);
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
         where r.user_id = v_uid and r.entity = 'settings' and r.id = v_id
           and coalesce(r._deleted, false) = false
      ) then
        if v_feat is null then v_feat := public.effective_features(v_uid); end if;
        v_max := nullif(v_feat->>'max_clinics', '')::int;
        if v_max is not null and v_max > 0
           and public.clinics_enforcement_on() then
          -- الأرقامُ محسوبةٌ قبل الحلقة (v_cl_done) — لقطةُ ما قبل الدفعة.
          -- اسمٌ قائمٌ فعلاً (اختلافُ ترميزٍ لا إضافة) لا يُحتسب.
          if not v_cl_done then
            v_names := public.clinic_names(v_uid);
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
     where user_id = v_uid and entity = v_entity and id = v_id;
    v_cur_cl := nullif(trim(both from cur.clinic_id), '');
    if v_entity <> 'settings' and (v_op_cl is not null or v_cur_cl is not null) then
      if not v_ro_done then
        v_ro := public.clinic_readonly_set(v_uid);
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

    if v_opid is not null and exists (select 1 from applied_ops where user_id = v_uid and op_id = v_opid) then
      select * into fin from sync_rows where user_id = v_uid and entity = v_entity and id = v_id;
      results := results || jsonb_build_object(
        'op_id', v_opid, 'entity', v_entity, 'id', v_id,
        'server_seq', fin.server_seq, 'applied_hlc', fin._hlc, 'skipped', true);
      continue;
    end if;

    select * into cur from sync_rows where user_id = v_uid and entity = v_entity and id = v_id;
    did_apply := false;

    if not found
       or hlc_is_newer(v_hlc, cur._hlc)
       or (cur._hlc is distinct from public.hlc_clamp_future(cur._hlc)
           and v_hlc = public.hlc_clamp_future(v_hlc)) then
      insert into sync_rows (user_id, entity, id, payload, clinic_id, _hlc, _deleted, _origin)
      values (v_uid, v_entity, v_id, v_payload, v_clinic, v_hlc, (v_action = 'delete'), v_origin)
      on conflict (user_id, entity, id) do update
        set payload   = excluded.payload,
            clinic_id = excluded.clinic_id,
            _hlc      = excluded._hlc,
            _deleted  = excluded._deleted,
            _origin   = excluded._origin;
      did_apply := true;
    end if;

    if v_opid is not null then
      insert into applied_ops (user_id, op_id) values (v_uid, v_opid)
      on conflict (user_id, op_id) do nothing;
    end if;

    select * into fin from sync_rows where user_id = v_uid and entity = v_entity and id = v_id;
    results := results || jsonb_build_object(
      'op_id', v_opid, 'entity', v_entity, 'id', v_id,
      'server_seq', fin.server_seq, 'applied_hlc', fin._hlc, 'applied', did_apply);
  end loop;

  return jsonb_build_object('results', results);
end;
$function$
;

insert into supabase_migrations.schema_migrations (version, name)
values ('0095', 'b07_clinic_delete_credit') on conflict (version) do nothing;

commit;
