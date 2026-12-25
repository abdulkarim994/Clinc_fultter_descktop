-- Local/review only. Additive RPC correction, no stored financial values
-- changed. The same predicate is used for empty classification and backfill.
-- The date ranges match the existing index keys in migrations 0133/0138.
set local lock_timeout = '5s';

-- Keep last month's report live until the configured 03:00 clinic-time
-- monthly close on day five. A single predicate governs both read + enqueue.
create or replace function app_private.money_close_cutoff_month(p_now timestamp)
returns text language sql immutable security invoker set search_path = '' as $$
  select to_char(date_trunc('month', p_now) -
    case when p_now < date_trunc('month', p_now) + interval '4 days 3 hours'
      then interval '1 month' else interval '0 months' end, 'YYYY-MM');
$$;
revoke all on function app_private.money_close_cutoff_month(timestamp) from public, anon, authenticated;

create or replace function app_private.money_verified_month_activity(p_tenant uuid, p_month text)
returns boolean language sql stable security invoker set search_path = '' as $$
  select exists (
    select 1 from public.sync_rows s
     where s.user_id=p_tenant and not s._deleted
       and s.entity in ('records','prosthetics','expenses')
       and (s.payload->>'date') >= p_month collate "C"
       and (s.payload->>'date') < app_private.m_next_month(p_month) collate "C"
  ) or exists (
    select 1 from public.sync_rows s
     where s.user_id=p_tenant and not s._deleted and s.entity='records'
       and (s.payload->>'incomeDate') >= p_month collate "C"
       and (s.payload->>'incomeDate') < app_private.m_next_month(p_month) collate "C"
  );
$$;
revoke all on function app_private.money_verified_month_activity(uuid,text) from public, anon, authenticated;

create or replace function public.get_money_months(p_months text[])
returns table(month text, clinic_key text, fields jsonb, doctor_pct numeric, source text,
              closed_at timestamptz, revision integer, pending_reclose boolean)
language plpgsql stable security definer set search_path to ''
as $function$
declare v_tenant uuid; v_cl text[]; m text; v_pct numeric;
        v_close_before text := app_private.money_close_cutoff_month(now() at time zone 'Africa/Tripoli');
begin
  perform app_private.require_finance();
  v_tenant := app_private.my_tenant();
  if v_tenant is null then return; end if;
  if coalesce(array_length(p_months,1),0) = 0 or array_length(p_months,1) > 24 then
    raise exception 'get_money_months: 1..24 months' using errcode='22023'; end if;
  v_cl := app_private.my_clinics();
  v_pct := app_private.money_doctor_pct(v_tenant);
  for m in select distinct x from unnest(p_months) x where x ~ '^[0-9]{4}-(0[1-9]|1[0-2])$' order by 1 loop
    if exists (select 1 from app_private.money_month_close c where c.tenant_id=v_tenant and c.month=m) then
      return query
      select c.month, c.clinic_key, c.fields, c.doctor_pct, 'closed'::text, c.closed_at, c.revision,
             exists (select 1 from app_private.money_close_queue q where q.tenant_id=v_tenant and q.month=m)
               or exists (select 1 from app_private.money_month_reopen r where r.tenant_id=v_tenant and r.month=m and r.status in ('open','closing','verification_failed'))
        from app_private.money_month_close c
       where c.tenant_id=v_tenant and c.month=m
         and (v_cl is null or (c.clinic_key like 'c:%' and substr(c.clinic_key,3) = any(v_cl)));
    elsif v_cl is not null and m < v_close_before then
      -- A clinic-scoped member must not learn whether another clinic has
      -- activity in this month. Only return its permitted closed/live rows.
      continue;
    elsif v_cl is null and not app_private.money_verified_month_activity(v_tenant, m) then
      -- Only this marker is safe for the client to render as zero: both
      -- accounting date and cross-month analysis incomeDate were checked.
      return query select m, ''::text, '{"empty_verified":true}'::jsonb, v_pct,
        'empty'::text, null::timestamptz, 0, false;
    elsif m >= v_close_before then
      return query
      select m, c.clinic_key, c.fields, v_pct, 'live'::text, null::timestamptz, 0, false
        from app_private.money_month_core_v2(v_tenant, m, v_pct::float8) c
       where (v_cl is null or (c.clinic_key like 'c:%' and substr(c.clinic_key,3) = any(v_cl)));
    else
      return query select m, ''::text, '{}'::jsonb, v_pct, 'unclosed'::text,
        null::timestamptz, 0, true;
    end if;
  end loop;
end $function$;

create or replace function public.request_money_close(p_months text[])
returns integer
language plpgsql volatile security definer set search_path to ''
as $function$
declare v_tenant uuid; v_n integer := 0; m text;
        v_close_before text := app_private.money_close_cutoff_month(now() at time zone 'Africa/Tripoli');
begin
  perform app_private.require_finance();
  v_tenant := app_private.my_tenant();
  if v_tenant is null then return 0; end if;
  if app_private.my_clinics() is not null then
    raise exception 'finance_close_requires_account_scope' using errcode='42501'; end if;
  if coalesce(array_length(p_months,1),0) = 0 or array_length(p_months,1) > 24 then
    raise exception 'request_money_close: 1..24 months' using errcode='22023'; end if;
  for m in select distinct x from unnest(p_months) x where x ~ '^[0-9]{4}-(0[1-9]|1[0-2])$' and x < v_close_before loop
    continue when exists (select 1 from app_private.money_month_close c where c.tenant_id=v_tenant and c.month=m);
    continue when exists (select 1 from app_private.money_month_reopen r where r.tenant_id=v_tenant and r.month=m and r.status in ('open','closing','verification_failed'));
    continue when not app_private.money_verified_month_activity(v_tenant, m);
    insert into app_private.money_close_queue(tenant_id, month, reason)
    values (v_tenant, m, 'backfill') on conflict (tenant_id, month) do nothing;
    if found then v_n := v_n + 1; end if;
  end loop;
  return v_n;
end $function$;

-- Scheduled close is idempotent even if the same cron job is replayed after
-- success. Preserve the existing explicit seed exclusion and reopen safety.
create or replace function app_private.money_enqueue_previous_month()
returns integer language plpgsql security definer set search_path = '' as $$
declare n integer;
begin
  with prev as (select to_char(date_trunc('month', now() at time zone 'Africa/Tripoli') - interval '1 month', 'YYYY-MM') m)
  insert into app_private.money_close_queue(tenant_id, month, reason)
  select u.id, prev.m, 'scheduled' from auth.users u, prev
   where not exists (select 1 from app_private.tenant_members tm where tm.user_id = u.id)
     and app_private.money_verified_month_activity(u.id, prev.m)
     and not exists (select 1 from app_private.money_month_close c where c.tenant_id=u.id and c.month=prev.m)
     and not exists (select 1 from app_private.money_month_reopen r where r.tenant_id=u.id and r.month=prev.m and r.status in ('open','closing','verification_failed'))
     and not exists (select 1 from public.sync_rows s where s.user_id=u.id and (s._origin='dSeed' or s.id like 't222-%')
                     and (substr(s.payload->>'date',1,7)=prev.m or substr(s.payload->>'incomeDate',1,7)=prev.m))
   on conflict (tenant_id, month) do nothing;
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function app_private.money_enqueue_previous_month() from public, anon, authenticated;

create or replace function public.get_money_year(p_year text)
returns table(month text, clinic_key text, fields jsonb, doctor_pct numeric, source text,
              closed_at timestamptz, revision integer, pending_reclose boolean)
language sql stable security definer set search_path = '' as $$
  select * from public.get_money_months(
    array(select p_year||'-'||lpad(i::text,2,'0') from generate_series(1,12) i));
$$;

revoke all on function public.get_money_year(text) from public, anon;
grant execute on function public.get_money_year(text) to authenticated;
revoke all on function public.request_money_close(text[]) from public, anon;
grant execute on function public.request_money_close(text[]) to authenticated;
revoke all on function public.get_money_months(text[]) from public, anon;
grant execute on function public.get_money_months(text[]) to authenticated;
notify pgrst, 'reload schema';
