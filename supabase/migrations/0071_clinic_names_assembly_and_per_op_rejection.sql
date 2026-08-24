-- ============================================================================
-- 0071 — م193: تجميع أسماء العيادات الصحيح + رفضٌ لكل عمليةٍ بلا إسقاط الدفعة
-- ============================================================================
--
--  العطلان (تجربة الجهاز على 2196 + فحص الإنتاج):
--   ١) العيادات تعيش في تمثيلين: كتلة app.config القديمة + صفوف عناصر
--      مستقلة cfg:l:clinics:<slug> بعد v30 (مع شواهد قبور). دوالّ 0068
--      كانت تقرأ الكتلة وحدها ⇒ لوحة التحكم عرضت عيادتين من خمس،
--      **وحارس القراءة-فقط لم يحمِ عيادات صفوف العناصر إطلاقاً**، وحارس
--      عدّ العيادات لا يرى إضافة عيادةٍ عبر صف عنصر.
--   ٢) apply_changes كانت ترفع استثناءً عند أول عملية عيادةٍ مقروءة ⇒
--      تسقط دفعة المزامنة كلها: صفوفٌ بريئة تُعاقَب، والمزامنة تنسدّ،
--      وتسجيل الخروج يُحجب (فشل syncNow قبل الخروج). الآن: العملية
--      المرفوضة تُعاد بعلامة rejected لكل عملية والبقية تمضي — العميل
--      يحجرها محلياً (البيانات محفوظة على الجهاز، لا حذف).
--
--  ترميز المقاطع (توأم encSeg في config_rows.dart حرفياً):
--      ~ → ~0   ثم   . → ~1   ثم   : → ~2

-- ── ١) التجميع الصحيح لأسماء عيادات حساب ────────────────────────────────────
-- الكتلة (مطروحاً منها ما نسخescaped سلاجه صفُّ عنصرٍ — حياً كان أو شاهدة)
-- ∪ قيم صفوف العناصر الحية. الاسم هو المعرّف في التطبيق.
create or replace function public.clinic_names(p_uid uuid)
returns jsonb
language sql
stable
security definer
set search_path to ''
as $$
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
  );
$$;
revoke all on function public.clinic_names(uuid) from public, anon;
grant execute on function public.clinic_names(uuid) to authenticated;

-- ── ٢) clinic_readonly_set v3 — على التجميع الكامل ──────────────────────────
create or replace function public.clinic_readonly_set(p_uid uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_enf     boolean := coalesce(
              (select (value->>'enforce_clinics')::boolean
                 from app_private.config where key = 'gate'), false);
  v_max     int := nullif(public.effective_features(p_uid)->>'max_clinics', '')::int;
  v_active  jsonb := public.effective_features(p_uid)->'active_clinics';
  v_all     jsonb;
  v_ro      jsonb;
begin
  if not v_enf or v_max is null or v_max <= 0
     or v_active is null or jsonb_typeof(v_active) <> 'array'
     or jsonb_array_length(v_active) = 0
     or jsonb_array_length(v_active) > v_max then
    return null;
  end if;

  v_all := public.clinic_names(p_uid);  -- م193: التجميع الكامل لا الكتلة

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
$$;
revoke all on function public.clinic_readonly_set(uuid) from public, anon;
grant execute on function public.clinic_readonly_set(uuid) to authenticated;

-- ── ٣) admin_get_clinics v2 — القائمة الكاملة للّوحة ────────────────────────
create or replace function public.admin_get_clinics(p_user uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_email  text := public._admin_guard();
  v_eff    jsonb := coalesce(public.effective_features(p_user), '{}'::jsonb);
begin
  return jsonb_build_object(
    'clinics',        public.clinic_names(p_user),  -- م193
    'active_clinics', coalesce(
                        case when jsonb_typeof(v_eff->'active_clinics') = 'array'
                             then v_eff->'active_clinics' end,
                        '[]'::jsonb),
    'max_clinics',    nullif(v_eff->>'max_clinics', '')::int,
    'extra_storage_mb', coalesce(
                        nullif(v_eff->>'extra_storage_mb', '')::bigint, 0),
    'readonly',       coalesce(public.clinic_readonly_set(p_user), '[]'::jsonb)
  );
end;
$$;
revoke all on function public.admin_get_clinics(uuid) from public, anon;
grant execute on function public.admin_get_clinics(uuid) to authenticated;

-- ── ٤) apply_changes v5 — رفضٌ لكل عملية + سدّ ثغرة عدّ صفوف العناصر ────────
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
begin
  if v_uid is null then
    raise exception 'apply_changes: not authenticated';
  end if;

  if not public.license_allows_sync(v_uid) then
    raise exception 'license: subscription inactive — activate to sync'
      using errcode = 'P0001';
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
    -- يُحتسب على الحدّ المجمّع. (0059 كانت تحرس الكتلة وحدها، والعميل
    -- الحديث يضيف العيادات صفوفَ عناصر — فكانت الإضافة تعبر الحارس.)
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
          v_names := public.clinic_names(v_uid);
          if jsonb_array_length(v_names) + 1 > v_max
             and not exists (
               select 1 from jsonb_array_elements(v_names) n
                where trim(both from n.value #>> '{}') =
                      trim(both from v_payload->'value'->>'v')
             ) then
            raise exception 'clinics_over_limit: % of %',
              jsonb_array_length(v_names) + 1, v_max using errcode = 'P0001';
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
