-- ============================================================================
--  S1 / هجرة 0126 — دوالُّ القراءة v2 (مسودة — غير مطبَّقة)
--    fetch_patient_history_v2 · fetch_entity_range_v2 · pull_changes_v2
-- ============================================================================
--  ⚠ ملفٌّ فقط. أسماءٌ جديدة؛ **القديمةُ لا تُلمس** (pull_changes, fetch_patient_history,
--  fetch_entity_range, fetch_entity_month) فالبناء المثبَّت 2416 يعمل كما هو.
--  تعتمد على فهارس 0125 (وعلى idx_sync_rows_user_txid_seq الحيّ). بلا كتابة.
--
--  عقدُ الإرجاع (jsonb) للدالتين المصفَّحتين:
--     { rows: [ sync_rows كاملةً بصيغة to_jsonb ], has_more: bool, next: {..}|null }
--     عضوٌ مسحوبةٌ عضويتُه ⇒ { error:'membership_revoked', rows:[], has_more:false, next:null }
--  لا اقتطاعَ صامت: نجلب limit+1 ونُرجع has_more + مؤشّر الصفحة التالية.
--  الحدّ يُقصّ إلى 1..2000.
--
--  الأمان: history/range = SECURITY INVOKER (RLS من 0122 تسري) + فلترةٌ صريحةٌ
--  بـ can_see_row **قبل LIMIT** للأعضاء فقط (v_clinics مرفوعةٌ خارج الاستعلام؛
--  المالك لا يدفع كلفة الاستدعاء). pull_changes_v2 = SECURITY DEFINER كأصلها (0123)
--  بفلترةٍ يدويةٍ. search_path كـ 0123/0124. EXECUTE لـ authenticated فقط (لا anon/public).
--
--  FX3 (M1/M2) — قرار الأمان: **أُبقيت INVOKER** (RLS 0122 تسري كخطّ دفاعٍ ثانٍ، ولا تضاعُف امتيازات)
--  وأُضيف مرشِّحٌ مسبقٌ رخيص للأعضاء:
--     v_clinics is null                                   -- مالك/admin: كلُّ المستأجر
--     or (entity <> 'settings' and clinic_id = any(v_clinics))
--     or app_private.can_see_row(...)                     -- المرجع الوحيد لبقية الحالات
--  هذا مطابقٌ دلالياً لـ can_see_row حرفياً: القاعدة (2) (0120) تُرجع true عند تطابق clinic_id
--  لكلّ كيانٍ غير settings (إعداداتُ staff:/stafflock: لا تتبع clinic_id فاستُثنيت كلُّها لتمرّ
--  على can_see_row)، وما لا يطابق يُترك لـ can_see_row فلا يُفقد ولا يُسرَّب شيءٌ. المرشِّح لا يمنح
--  رؤيةً أبداً بنفسه إلا حيث تمنحها can_see_row. رُفض بديلُ SECURITY DEFINER لأنه ينسخ منطق RLS
--  يدوياً (خطرُ انحراف عند تعديل 0120) ويتجاوز السياسة؛ pull_changes_v2 DEFINER كأصلها (0123) فحسب.
--  يُبقي نفسَ المعاملة في السياسة RLS (التي تستدعي can_see_row لكلّ صفٍّ) — قِس EXPLAIN كعضو (D1).
--
--  ── fetch_patient_history_v2 ───────────────────────────────────────────────
--  نفسُ مجموعة النتائج الدلالية لـ fetch_patient_history(text,text) (0124) لكن:
--    • حيّةٌ فقط (`not _deleted`) — الشواهد لا تصل جهازاً لم يرَ الصفَّ أصلاً، والسحبُ يحمل
--      الحذفَ للأجهزة التي رأته. (القديمة تُعيد الشواهد؛ تلك تبقى للبناء 2416.)
--    • بلا سقف 2000 صامت: مؤشّر (txid, entity, id) تصاعدياً.
--    • المطابقةُ على تعبيراتٍ تطابق فهارس 0125 حرفياً: nullif(trim(payload->>'patient_id'),'') ،
--      nullif(trim(payload->>'patient_name'),'') ، وللمرضى id = key أو nullif(trim(name),'').
--    • (M4) فرعان UNION ALL مفصولان لكلّ كيان (patient_id / patient_name) — كلٌّ يطابق فهرسه الجزئيّ
--      ويُرتَّب (txid, id) ويتوقّف عند LIMIT؛ لا OR ⇒ لا BitmapOr؛ تكرارٌ مستبعَدٌ بالبناء وdistinct on.
--
--  ── fetch_entity_range_v2 ──────────────────────────────────────────────────
--  نطاقٌ [p_from, p_to) — **p_to حصريّ** (القديمة شاملة). keyset (date, id) بمقارنة صفّ.
--  p_include_deleted (افتراضي true = تكافؤ القديمة: الشواهد مشمولة، فهرس 0114) أو false
--  (حيّةٌ فقط، فهرس 0125 (1)). فرعان منفصلان كي يُثبت المخطِّط شرط الفهرس الجزئي.
--
--  ── pull_changes_v2 ────────────────────────────────────────────────────────
--  نفسُ التوقيع والمخرجات حرفياً (rows, safe, archive_horizon, horizon) —
--  مقارنةُ صفٍّ (txid, server_seq) > (P, S) بدل OR فيصبح الحدّ الأدنى للفهرس هو المؤشّر نفسه
--  لا p_lower الثابت (اكتشاف H2). فرعان: بلا مؤشّر / مع مؤشّر.
--
--  التراجع: supabase/rollback/0126_sync_read_rpcs_v2.sql
-- ============================================================================

set lock_timeout = '10s';

-- ── fetch_patient_history_v2 ────────────────────────────────────────────────
create or replace function public.fetch_patient_history_v2(
  p_key          text,
  p_name         text,
  p_after_txid   bigint  default null,
  p_after_entity text    default null,
  p_after_id     text    default null,
  p_limit        integer default 1000
)
returns jsonb
language plpgsql
stable
security invoker
set search_path to 'public', 'extensions', 'pg_temp'
as $function$
declare
  v_tenant  uuid;
  v_clinics text[];
  v_lim     integer := least(greatest(coalesce(p_limit, 1000), 1), 2000);
  v_key     text := nullif(trim(coalesce(p_key, '')), '');
  v_nm      text := nullif(trim(coalesce(p_name, '')), '');
  v_ae      text := coalesce(p_after_entity, '');
  v_ai      text := coalesce(p_after_id, '');
  v_rows    jsonb;
  v_more    boolean;
  v_next    jsonb;
begin
  if auth.uid() is null then
    raise exception 'fetch_patient_history_v2: not authenticated' using errcode = '28000';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return jsonb_build_object('error', 'membership_revoked', 'rows', '[]'::jsonb,
                              'has_more', false, 'next', null);
  end if;
  if v_key is null and v_nm is null then
    return jsonb_build_object('rows', '[]'::jsonb, 'has_more', false, 'next', null);
  end if;
  v_clinics := app_private.my_clinics();

  -- M4: كلُّ OR مفصولٌ إلى فروع UNION ALL **مفصولةِ المجموعات** (لا تكرار): كلُّ فرعٍ يطابق فهرسه
  -- الجزئيّ ويتوقّف عند LIMIT بترتيب (txid, id). الفرعُ الثاني يستثني ما طابقه الأوّل
  -- (`v_key is null or … is distinct from v_key`) فلا صفَّ يظهر مرّتين؛ وranked يحذف أيَّ تكرارٍ
  -- متبقٍّ بـ (entity, id) احتياطاً (dedupe by id).
  with page as (
    (select s.*
        from public.sync_rows s
       where s.user_id = v_tenant and s.entity = 'patients' and not s._deleted
         and s.id = v_key
         and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and ('patients' > v_ae or ('patients' = v_ae and s.id > v_ai))))
         and (v_clinics is null
              or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
              or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
       order by s.txid, s.id
       limit v_lim + 1)
    union all
    (select s.*
        from public.sync_rows s
       where s.user_id = v_tenant and s.entity = 'patients' and not s._deleted
         and (v_key is null or s.id <> v_key)
         and nullif(trim(s.payload ->> 'name'), '') = v_nm
         and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and ('patients' > v_ae or ('patients' = v_ae and s.id > v_ai))))
         and (v_clinics is null
              or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
              or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
       order by s.txid, s.id
       limit v_lim + 1)
    union all
    select l.*
      from unnest(array['records', 'prosthetics', 'debts', 'appointments',
                        'xrays', 'queue_patients']) as e(ent)
     cross join lateral (
       select s.*
         from public.sync_rows s
        where s.user_id = v_tenant
          and s.entity = e.ent
          and not s._deleted
          and nullif(trim(s.payload ->> 'patient_id'), '') = v_key
          and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and (e.ent > v_ae or (e.ent = v_ae and s.id > v_ai))))
          and (v_clinics is null
              or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
              or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
        order by s.txid, s.id
        limit v_lim + 1
     ) l
    union all
    select l.*
      from unnest(array['records', 'prosthetics', 'debts', 'appointments',
                        'xrays', 'queue_patients']) as e(ent)
     cross join lateral (
       select s.*
         from public.sync_rows s
        where s.user_id = v_tenant
          and s.entity = e.ent
          and not s._deleted
          and nullif(trim(s.payload ->> 'patient_name'), '') = v_nm
          and (v_key is null
               or nullif(trim(s.payload ->> 'patient_id'), '') is distinct from v_key)
          and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and (e.ent > v_ae or (e.ent = v_ae and s.id > v_ai))))
          and (v_clinics is null
              or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
              or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
        order by s.txid, s.id
        limit v_lim + 1
     ) l
  ),
  dedup as (
    select distinct on (p.entity, p.id) p.* from page p
     order by p.entity, p.id
  ),
  ranked as (
    select p.*, row_number() over (order by p.txid, p.entity, p.id) as _k_rn
      from dedup p
  )
  select coalesce(jsonb_agg(to_jsonb(r) - '_k_rn' order by r._k_rn)
                    filter (where r._k_rn <= v_lim), '[]'::jsonb),
         count(*) > v_lim,
         (array_agg(jsonb_build_object('txid', r.txid, 'entity', r.entity, 'id', r.id))
            filter (where r._k_rn = v_lim))[1]
    into v_rows, v_more, v_next
    from ranked r
   where r._k_rn <= v_lim + 1;

  return jsonb_build_object('rows', v_rows, 'has_more', v_more,
                            'next', case when v_more then v_next else null end);
end
$function$;

comment on function public.fetch_patient_history_v2(text, text, bigint, text, text, integer) is
  'S1/0126 — ملفّ المريض بصفحاتٍ keyset (txid, entity, id) بلا اقتطاعٍ صامت؛ حيّةٌ فقط؛ '
  'تعبيراتٌ تطابق فهارس 0125؛ INVOKER + can_see_row للأعضاء قبل LIMIT.';

revoke all on function public.fetch_patient_history_v2(text, text, bigint, text, text, integer)
  from public, anon;
grant execute on function public.fetch_patient_history_v2(text, text, bigint, text, text, integer)
  to authenticated;

-- ── fetch_entity_range_v2 ───────────────────────────────────────────────────
create or replace function public.fetch_entity_range_v2(
  p_entity          text,
  p_from            text,
  p_to              text,
  p_after_date      text    default null,
  p_after_id        text    default null,
  p_limit           integer default 1000,
  p_include_deleted boolean default true
)
returns jsonb
language plpgsql
stable
security invoker
set search_path to 'public', 'extensions', 'pg_temp'
as $function$
declare
  v_tenant  uuid;
  v_clinics text[];
  v_lim     integer := least(greatest(coalesce(p_limit, 1000), 1), 2000);
  v_from    text := coalesce(p_from, '');
  v_to      text := coalesce(p_to, '9999-12-31');   -- حصريّ
  v_ad      text := coalesce(p_after_date, '');
  v_ai      text := coalesce(p_after_id, '');
  v_rows    jsonb;
  v_more    boolean;
  v_next    jsonb;
begin
  if auth.uid() is null then
    raise exception 'fetch_entity_range_v2: not authenticated' using errcode = '28000';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return jsonb_build_object('error', 'membership_revoked', 'rows', '[]'::jsonb,
                              'has_more', false, 'next', null);
  end if;
  if p_entity is null
     or p_entity not in ('records', 'prosthetics', 'expenses', 'debts', 'appointments') then
    return jsonb_build_object('rows', '[]'::jsonb, 'has_more', false, 'next', null);
  end if;
  v_clinics := app_private.my_clinics();

  if coalesce(p_include_deleted, true) then
    -- كالقديمة: الشواهد مشمولة (فهرس 0114، بلا شرط NOT _deleted)
    with page as (
      select s.*, (s.payload ->> 'date') as _k_date
        from public.sync_rows s
       where s.user_id = v_tenant
         and s.entity = p_entity
         and (s.payload ->> 'date') >= v_from
         and (s.payload ->> 'date') <  v_to
         and (s.payload ->> 'date') <> ''
         and ((s.payload ->> 'date'), s.id) > (v_ad, v_ai)   -- بلا مؤشّر: ('','') ⇒ الكلّ
         and (v_clinics is null
              or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
              or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
       order by (s.payload ->> 'date'), s.id
       limit v_lim + 1
    ),
    ranked as (
      select p.*, row_number() over (order by p._k_date, p.id) as _k_rn from page p
    )
    select coalesce(jsonb_agg(to_jsonb(r) - '_k_rn' - '_k_date' order by r._k_rn)
                      filter (where r._k_rn <= v_lim), '[]'::jsonb),
           count(*) > v_lim,
           (array_agg(jsonb_build_object('date', r._k_date, 'id', r.id))
              filter (where r._k_rn = v_lim))[1]
      into v_rows, v_more, v_next
      from ranked r;
  else
    -- حيّةٌ فقط (فهرس 0125 (1))
    with page as (
      select s.*, (s.payload ->> 'date') as _k_date
        from public.sync_rows s
       where s.user_id = v_tenant
         and s.entity = p_entity
         and not s._deleted
         and (s.payload ->> 'date') >= v_from
         and (s.payload ->> 'date') <  v_to
         and (s.payload ->> 'date') <> ''
         and ((s.payload ->> 'date'), s.id) > (v_ad, v_ai)   -- بلا مؤشّر: ('','') ⇒ الكلّ
         and (v_clinics is null
              or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
              or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
       order by (s.payload ->> 'date'), s.id
       limit v_lim + 1
    ),
    ranked as (
      select p.*, row_number() over (order by p._k_date, p.id) as _k_rn from page p
    )
    select coalesce(jsonb_agg(to_jsonb(r) - '_k_rn' - '_k_date' order by r._k_rn)
                      filter (where r._k_rn <= v_lim), '[]'::jsonb),
           count(*) > v_lim,
           (array_agg(jsonb_build_object('date', r._k_date, 'id', r.id))
              filter (where r._k_rn = v_lim))[1]
      into v_rows, v_more, v_next
      from ranked r;
  end if;

  return jsonb_build_object('rows', v_rows, 'has_more', v_more,
                            'next', case when v_more then v_next else null end);
end
$function$;

comment on function public.fetch_entity_range_v2(text, text, text, text, text, integer, boolean) is
  'S1/0126 — نطاق [from, to) حصريّ بلا LIKE، keyset (date, id) بمقارنة صفّ، has_more بلا اقتطاع. '
  'p_include_deleted=true يطابق القديمة (شواهد). INVOKER + can_see_row للأعضاء.';

revoke all on function public.fetch_entity_range_v2(text, text, text, text, text, integer, boolean)
  from public, anon;
grant execute on function public.fetch_entity_range_v2(text, text, text, text, text, integer, boolean)
  to authenticated;

-- ── pull_changes_v2 ─────────────────────────────────────────────────────────
create or replace function public.pull_changes_v2(
  p_lower     bigint  default 0,
  p_page_txid bigint  default null::bigint,
  p_page_seq  bigint  default 0,
  p_upto      bigint  default null::bigint,
  p_limit     integer default 500)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'extensions', 'pg_temp'
as $function$
declare
  v_tenant  uuid;
  v_clinics text[];
  v_safe    bigint;
  v_rows    jsonb;
  v_hor     bigint;
  v_lim     integer := least(greatest(coalesce(p_limit, 500), 1), 2000);
begin
  if auth.uid() is null then raise exception 'pull_changes: not authenticated'; end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return jsonb_build_object('error', 'membership_revoked', 'rows', '[]'::jsonb,
                              'safe', coalesce(p_lower, 0), 'archive_horizon', 0);
  end if;
  v_clinics := app_private.my_clinics();
  v_safe := coalesce(p_upto, pg_snapshot_xmin(pg_current_snapshot())::text::bigint);

  if p_page_txid is null then
    select coalesce(jsonb_agg(to_jsonb(t) order by t.txid, t.server_seq), '[]'::jsonb)
      into v_rows
      from (
        select * from sync_rows
         where user_id = v_tenant
           and txid >= coalesce(p_lower, 0) and txid < v_safe
           and (v_clinics is null
                or (entity <> 'settings' and clinic_id = any (v_clinics))
                or app_private.can_see_row(entity, id, clinic_id, payload))
         order by txid, server_seq
         limit v_lim
      ) t;
  else
    select coalesce(jsonb_agg(to_jsonb(t) order by t.txid, t.server_seq), '[]'::jsonb)
      into v_rows
      from (
        select * from sync_rows
         where user_id = v_tenant
           and txid >= greatest(coalesce(p_lower, 0), p_page_txid) and txid < v_safe
           and (txid, server_seq) > (p_page_txid, coalesce(p_page_seq, 0))
           and (v_clinics is null
                or (entity <> 'settings' and clinic_id = any (v_clinics))
                or app_private.can_see_row(entity, id, clinic_id, payload))
         order by txid, server_seq
         limit v_lim
      ) t;
  end if;

  select max_archived_txid into v_hor from public.archive_horizon where user_id = v_tenant;
  return jsonb_build_object('rows', v_rows, 'safe', v_safe,
                            'archive_horizon', coalesce(v_hor, 0),
    'horizon', coalesce((select min(cursor_txid) from public.device_sync_state
                          where user_id = v_tenant
                            and last_seen_at > now() - interval '30 days'), 0));
end
$function$;

comment on function public.pull_changes_v2(bigint, bigint, bigint, bigint, integer) is
  'S1/0126 — pull_changes بمقارنة صفّ (txid, server_seq) > (P, S) بدل OR؛ المخرجات نفسها حرفياً. '
  'DEFINER كالأصل، فلترة can_see_row قبل LIMIT للأعضاء.';

revoke all on function public.pull_changes_v2(bigint, bigint, bigint, bigint, integer)
  from public, anon;
grant execute on function public.pull_changes_v2(bigint, bigint, bigint, bigint, integer)
  to authenticated;

reset lock_timeout;
