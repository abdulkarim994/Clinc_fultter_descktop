-- Rollback لـ 0130_bootstrap_registry_scoped.sql — يعيد bootstrap_window كما في 0127 حرفياً
-- (مرحلة 0 = سجلّ المرضى كلُّه). لا يُسقط الدالة (0127 يبقى مطبَّقاً).
begin;
set local lock_timeout = '10s';

create or replace function public.bootstrap_window(
  p_since      date,
  p_phase      integer default 0,
  p_after_a    text    default null,
  p_after_b    text    default null,
  p_hw         bigint  default null,
  p_limit      integer default 1000,
  p_appt_since date    default null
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
  v_phase   integer := coalesce(p_phase, 0);
  v_since   text;
  v_hw      bigint;
  v_maxtx   bigint;
  v_maxseq  bigint;
  v_filter  constant text :=
    ' and ($6 is null or (s.entity <> ''settings'' and s.clinic_id = any ($6))
            or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))';
  v_inner   text;
  v_ent     text;
  v_rows    jsonb;
  v_more    boolean;
  v_last    jsonb;
  v_next    jsonb;
begin
  if auth.uid() is null then
    raise exception 'bootstrap_window: not authenticated' using errcode = '28000';
  end if;
  if p_since is null then
    raise exception 'bootstrap_window: p_since required' using errcode = '22023';
  end if;
  if v_phase < 0 or v_phase > 12 then
    raise exception 'bootstrap_window: bad phase %', v_phase using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return jsonb_build_object('error', 'membership_revoked', 'rows', '[]'::jsonb,
                              'has_more', false, 'next', null, 'high_water', coalesce(p_hw, 0));
  end if;
  v_clinics := app_private.my_clinics();

  v_hw := coalesce(p_hw, pg_snapshot_xmin(pg_current_snapshot())::text::bigint);
  if p_hw is null then
    select s.txid, s.server_seq into v_maxtx, v_maxseq
      from public.sync_rows s
     where s.user_id = v_tenant
       and (v_clinics is null
            or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
            or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
     order by s.txid desc, s.server_seq desc
     limit 1;
  end if;

  v_since := to_char(case when v_phase = 6 then coalesce(p_appt_since, p_since) else p_since end,
                     'YYYY-MM-DD');

  if v_phase in (0, 1, 2) then
    v_ent := (array['patients', 'settings', 'employees'])[v_phase + 1];
    v_inner := format(
      'select s.*, ''''::text as _ka, s.id as _kb from public.sync_rows s
        where s.user_id = $1 and s.entity = %L and not s._deleted
          and s.id > coalesce($4, '''') %s
        order by s.id limit $5', v_ent, v_filter);
  elsif v_phase between 3 and 8 then
    v_ent := (array['records', 'prosthetics', 'expenses', 'appointments', 'debts',
                    'queue_patients'])[v_phase - 2];
    v_inner := format(
      'select s.*, (s.payload ->> ''date'') as _ka, s.id as _kb from public.sync_rows s
        where s.user_id = $1 and s.entity = %L and not s._deleted
          and (s.payload ->> ''date'') >= $2
          and ((s.payload ->> ''date''), s.id) > (coalesce($3, ''''), coalesce($4, '''')) %s
        order by (s.payload ->> ''date''), s.id limit $5', v_ent, v_filter);
  elsif v_phase = 9 then
    v_inner := format(
      'select s.*, ''''::text as _ka, s.id as _kb from public.sync_rows s
        where s.user_id = $1 and s.entity = ''debts'' and not s._deleted
          and public.debt_is_open(s.payload)
          and ((s.payload ->> ''date'') is null or (s.payload ->> ''date'') < $2)
          and s.id > coalesce($4, '''') %s
        order by s.id limit $5', v_filter);
  elsif v_phase = 10 then
    v_inner :=
      'select l.*, d.id as _ka, l.id as _kb
         from public.sync_rows d
        cross join lateral (
          select s.* from public.sync_rows s
           where s.user_id = $1 and s.entity = ''records'' and not s._deleted
             and (s.payload ->> ''debtId'') = d.id
             and ((s.payload ->> ''date'') is null or (s.payload ->> ''date'') < $2)' || v_filter || '
        ) l
        where d.user_id = $1 and d.entity = ''debts'' and not d._deleted
          and public.debt_is_open(d.payload)
          and d.id >= coalesce($3, '''')
          and (d.id, l.id) > (coalesce($3, ''''), coalesce($4, ''''))
        order by d.id, l.id limit $5';
  elsif v_phase = 12 then
    -- B1: صفوفٌ حيّةٌ بلا تاريخٍ (null/'') لكيانات مؤرَّخة — لا صفَّ يُتخطّى للأبد.
    -- keyset (entity, id) ؛ الفهرس idx_sync_rows_live_undated (0125 (7)).
    v_inner := format(
      'select s.*, s.entity as _ka, s.id as _kb from public.sync_rows s
        where s.user_id = $1 and not s._deleted
          and coalesce(s.payload ->> ''date'', '''') = ''''
          and s.entity in (''records'', ''prosthetics'', ''expenses'', ''appointments'',
                           ''debts'', ''queue_patients'')
          and (s.entity, s.id) > (coalesce($3, ''''), coalesce($4, '''')) %s
        order by s.entity, s.id limit $5', v_filter);
  else
    v_inner := format(
      'select s.*, ''''::text as _ka, s.id as _kb from public.sync_rows s
        where s.user_id = $1 and s.entity = ''prosthetics'' and not s._deleted
          and s.id > coalesce($4, '''')
          and ((s.payload ->> ''date'') is null or (s.payload ->> ''date'') < $2)
          and s.id in (select d.payload ->> ''prostheticId'' from public.sync_rows d
                        where d.user_id = $1 and d.entity = ''debts'' and not d._deleted
                          and public.debt_is_open(d.payload)
                          and (d.payload ->> ''prostheticId'') is not null) %s
        order by s.id limit $5', v_filter);
  end if;

  execute format(
    'select coalesce(jsonb_agg(to_jsonb(r) - ''_ka'' - ''_kb'' - ''_k_rn'' order by r._k_rn)
                       filter (where r._k_rn <= %1$s), ''[]''::jsonb),
            count(*) > %1$s,
            (array_agg(jsonb_build_object(''a'', r._ka, ''b'', r._kb))
               filter (where r._k_rn = %1$s))[1]
       from (select q.*, row_number() over (order by q._ka, q._kb) as _k_rn
               from (%2$s) q) r', v_lim, v_inner)
    into v_rows, v_more, v_last
    using v_tenant, v_since, p_after_a, p_after_b, v_lim + 1, v_clinics;

  if v_more then
    v_next := jsonb_build_object('phase', v_phase, 'a', v_last -> 'a', 'b', v_last -> 'b');
  elsif v_phase < 12 then
    v_next := jsonb_build_object('phase', v_phase + 1, 'a', null, 'b', null);
  else
    v_next := null;
  end if;

  return jsonb_build_object('rows', v_rows, 'has_more', v_next is not null, 'next', v_next,
                            'high_water', v_hw, 'max_txid', v_maxtx, 'max_server_seq', v_maxseq);
end
$function$;

comment on function public.bootstrap_window(date, integer, text, text, bigint, integer, date) is
  'S6/0127 — نافذة أول مزامنة: سجلّ المرضى + الإعدادات + ما بعد p_since + كلّ الديون المفتوحة '
  'ومرتبطاتها + مواعيد المستقبل؛ keyset بمراحل؛ high_water لبدء السحب العاديّ. INVOKER + can_see_row.';

revoke all on function public.bootstrap_window(date, integer, text, text, bigint, integer, date)
  from public, anon;
grant execute on function public.bootstrap_window(date, integer, text, text, bigint, integer, date)
  to authenticated;

comment on function public.bootstrap_window(date, integer, text, text, bigint, integer, date) is
  'S6/0127 — نافذة أول مزامنة: سجلّ المرضى + الإعدادات + ما بعد p_since + كلّ الديون المفتوحة '
  'ومرتبطاتها + مواعيد المستقبل؛ keyset بمراحل؛ high_water لبدء السحب العاديّ. INVOKER + can_see_row.';

revoke all on function public.bootstrap_window(date, integer, text, text, bigint, integer, date)
  from public, anon;
grant execute on function public.bootstrap_window(date, integer, text, text, bigint, integer, date)
  to authenticated;
commit;
