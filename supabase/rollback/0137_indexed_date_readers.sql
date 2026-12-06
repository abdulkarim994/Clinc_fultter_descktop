-- Restore exact function definitions captured from production before 0136.
CREATE OR REPLACE FUNCTION public.fetch_entity_month(p_entity text, p_month text, p_limit integer DEFAULT 5000)
 RETURNS SETOF public.sync_rows
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
declare
  v_lim integer := least(coalesce(p_limit, 5000), 20000);
  v_hi  text;
begin
  if p_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
     and left(p_month, 4) <> '0000'
     and p_month <> '9999-12' then
    -- الشهر التالي بصيغة YYYY-MM (2026-12 ⇒ 2027-01).
    v_hi := to_char(to_date(p_month || '-01', 'YYYY-MM-DD') + interval '1 month',
                    'YYYY-MM');

    return query
      select s.*
        from public.sync_rows s
       where s.user_id = (select app_private.my_tenant())
         and s.entity = p_entity
         and s._deleted = false
         and (s.payload ->> 'date') >= p_month       -- نطاقٌ فهرسيّ (0114)
         and (s.payload ->> 'date') <  v_hi
         and (s.payload ->> 'date') like p_month || '%'  -- إعادةُ فحصٍ: الدلالة القديمة حرفياً
       order by (s.payload ->> 'date'), s.id
       limit v_lim;
  else
    -- صيغةٌ غير YYYY-MM ⇒ السلوكُ القديم حرفياً (LIKE وحده).
    return query
      select s.*
        from public.sync_rows s
       where s.user_id = (select app_private.my_tenant())
         and s.entity = p_entity
         and s._deleted = false
         and (s.payload ->> 'date') like p_month || '%'
       order by (s.payload ->> 'date'), s.id
       limit v_lim;
  end if;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.fetch_entity_range_v2(p_entity text, p_from text, p_to text, p_after_date text DEFAULT NULL::text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 1000, p_include_deleted boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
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
$function$
;

CREATE OR REPLACE FUNCTION public.fetch_entity_range(p_entity text, p_from text, p_to text, p_after_date text DEFAULT NULL::text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 1000)
 RETURNS SETOF public.sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  select *
  from public.sync_rows
  where user_id = (select app_private.my_tenant())
    and entity = p_entity
    and p_entity in ('records', 'prosthetics', 'expenses', 'debts', 'appointments')
    and coalesce(payload->>'date', '') <> ''
    and (payload->>'date') >= coalesce(p_from, '')
    and (payload->>'date') <= coalesce(p_to, '9999-12-31')
    and (
      p_after_date is null
      or (payload->>'date', id) > (p_after_date, coalesce(p_after_id, ''))
    )
  order by (payload->>'date'), id
  limit greatest(1, least(coalesce(p_limit, 1000), 2000));
$function$
;
