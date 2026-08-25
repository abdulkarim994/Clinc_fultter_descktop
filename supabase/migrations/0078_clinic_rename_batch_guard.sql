-- ════════════════════════════════════════════════════════════════════════════
--  م204 — apply_changes v6: إعادةُ تسمية العيادة تعبر، والحارسُ لا يقتل الدفعة
-- ════════════════════════════════════════════════════════════════════════════
--
--  بلاغ المالك: «غيرت من ملاذ جرب لمحمد حسين، ما تغير عالكمبيوتر شي —
--  أغلقت التطبيق عدة مرات، مزامنة، أي شي، ما يتغير».
--
--  الجذر المقيس على الإنتاج (لا تخمين):
--   • صفُّ «د.ملاذ رجب» حيٌّ على الخادم منذ 2026-07-29 ولا أثرَ للاسم
--     الجديد إطلاقاً ⇒ الدفعُ نفسه لم يصل.
--   • حسابُ المالك: max_clinics = 1، أسماؤه الحيّة = 5 (حالةُ تجاوزٍ
--     مشروعة بقاعدة م192: الزائد يُحفظ قراءةً فقط ولا يُحذف)،
--     وenforce_clinics = true.
--   • حارسُ م193 يرى صفَّ الاسم الجديد إضافةً: 5+1 > 1 ⇒
--     raise exception ⇒ **الدفعة كلها تفشل** ⇒ إعادةُ محاولةٍ حتميةُ
--     الفشل ⇒ حَجرٌ بعد 8 (بطاقة «عناصر تحتاج انتباهاً» التي سأل عنها
--     المالك) ⇒ لا شيء يتزامن.
--
--  لا مساسَ بأي عقدٍ آخر: نفسُ v5 حرفياً ما عدا حارسَ صفوف العيادات
--  (وعيُ الدفعة + رفضٌ لكل عملية) وتصريحاتِ متغيراته.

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
  results   jsonb := '[]'::jsonb;
  v_cc      int;
  v_guard   jsonb;
  v_ro      jsonb;
  v_ro_done boolean := false;
  v_active  jsonb;
  v_op_cl   text;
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
    select count(*) into v_cl_batch_dels
      from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) d(op)
     where d.op->>'entity' = 'settings'
       and coalesce(d.op->>'action', 'upsert') = 'delete'
       and coalesce(d.op->>'id', d.op->'row'->>'id') like 'cfg:l:clinics:%'
       and exists (
         select 1 from sync_rows r
          where r.user_id = v_uid and r.entity = 'settings'
            and r.id = coalesce(d.op->>'id', d.op->'row'->>'id')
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
      v_active := public.effective_features(v_uid)->'active_clinics';
      if v_active is not null and jsonb_typeof(v_active) = 'array'
         and jsonb_array_length(v_active) > 0
         and jsonb_array_length(v_active) <=
             coalesce(nullif(public.effective_features(v_uid)->>'max_clinics','')::int,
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
        v_max := nullif(public.effective_features(v_uid)->>'max_clinics', '')::int;
        if v_max is not null and v_max > 0
           and coalesce(
                 (select (value->>'enforce_clinics')::boolean
                    from app_private.config where key = 'gate'), false) then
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
    if v_op_cl is not null and v_entity <> 'settings' then
      if not v_ro_done then
        v_ro := public.clinic_readonly_set(v_uid);
        v_ro_done := true;
      end if;
      if v_ro is not null and exists (
        select 1 from jsonb_array_elements(v_ro) r
         where trim(both from r.value #>> '{}') = v_op_cl
      ) then
        results := results || jsonb_build_object(
          'op_id', v_opid, 'entity', v_entity, 'id', v_id,
          'rejected', 'clinic_readonly', 'clinic', v_op_cl);
        continue;
      end if;
    end if;

    v_hlc := public.hlc_clamp_future(v_hlc);
    if v_payload ? '_hlc' then
      v_payload := jsonb_set(v_payload, '{_hlc}', to_jsonb(v_hlc));
    end if;

    if v_opid is not null and exists (select 1 from applied_ops where op_id = v_opid) then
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
      on conflict (op_id) do nothing;
    end if;

    select * into fin from sync_rows where user_id = v_uid and entity = v_entity and id = v_id;
    results := results || jsonb_build_object(
      'op_id', v_opid, 'entity', v_entity, 'id', v_id,
      'server_seq', fin.server_seq, 'applied_hlc', fin._hlc, 'applied', did_apply);
  end loop;

  return jsonb_build_object('results', results);
end;
$function$;
