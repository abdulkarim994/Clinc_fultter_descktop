-- ============================================================================
--  R1 / هجرة 0128 — لقطات الأرباح الشهرية على الخادم (مسودة — غير مطبَّقة)
-- ============================================================================
--  ⚠ ملفٌّ فقط؛ لم يُطبَّق على أي قاعدة. جهازٌ جديد يحصل على إجماليات الأشهر القديمة
--  من هذه اللقطات بدل تنزيل كل صفوف الشهر (انظر BRIEF_R.md — العقد).
--
--  الجدول public.money_month_snapshots: RLS مفعّل، بلا سياسات، بلا أي منح؛ لا يلمسه إلا
--  دوال DEFINER أدناه (مالكها postgres ⇒ تتجاوز RLS).
--
--  البصمة (fp) لشهر M ولمستأجر T (من sync_rows، تشمل الشواهد _deleted):
--    R = كيانات records/prosthetics/expenses حيث substr(payload->>'date',1,7)=M،
--        أو (records فقط) substr(payload->>'incomeDate',1,7)=M
--    D = ديون (entity='debts') يُشار إلى id كلٍّ منها بـ payload->>'debtId' لصفوف R
--    fp = md5(count(R) ':' coalesce(max txid R,0) ':' md5(string_agg(D.id:type:_deleted, ',' order by D.id)))
--    انحراف صغير عن النص: عند غياب الديون يكون string_agg NULL فيُستبدل md5('') لئلا تصير البصمة NULL.
--    live_count = عدد صفوف R الحيّة المؤرَّخة M بحقل date فقط (لا incomeDate).
--    max_txid  = greatest(max txid R, max txid D) (0 إن لا شيء).
--
--  الأعضاء (tenant_members): الهوية كمالك = لا صفَّ في app_private.tenant_members.
--    • اسم عيادة العضو: app_private.my_clinics() يعيد أسماء العيادات نفسها المخزَّنة في
--      sync_rows.clinic_id (= TRIM(اسم العيادة)) ، والمفتاح 'c:<الاسم>' ⇒ مطابقة مباشرة موثوقة.
--      NULL ⇒ (مالك/admin/غير مطبِّق) يرى كل المفاتيح؛ مصفوفة ⇒ مفاتيح 'c:' ضمنها فقط، لا '*'.
--      مسحوب (my_tenant NULL) ⇒ لا شيء.
--    • money_month_fingerprints: للمالك فقط (الأعضاء يحصلون على 0 صفوف) كي لا تتسرّب
--      أعدادُ/بصمات كل العيادات؛ الأعضاء لا يرفعون لقطات.
--    • upsert: المالك فقط؛ العضو (أيّ دور) ⇒ false.
--
--  التراجع: supabase/rollback/0128_money_month_snapshots.sql
-- ============================================================================

set lock_timeout = '10s';

create table if not exists public.money_month_snapshots (
  user_id       uuid        not null,
  clinic_key    text        not null,
  month         text        not null,
  calc_version  int         not null,
  fields        jsonb       not null,
  uses_fallback boolean     not null default false,
  doctor_pct    numeric,
  fp            text        not null,
  built_at      timestamptz not null default now(),
  built_by      uuid        default auth.uid(),
  primary key (user_id, clinic_key, month),
  constraint money_month_snapshots_month_fmt check (month ~ '^[0-9]{4}-[0-9]{2}$'),
  constraint money_month_snapshots_key_fmt
    check (clinic_key = '*' or clinic_key like 'c:%')
);

alter table public.money_month_snapshots enable row level security;
revoke all on table public.money_month_snapshots from public, anon, authenticated;

-- ───────────────────────── money_month_fp (داخلية) ─────────────────────────
-- لا تُمنح لأحد: تأخذ p_tenant اعتباطياً، فتُستدعى من دوال DEFINER أدناه فقط.
-- الفهارس: idx_sync_rows_user_entity_date (0114) لنطاق date؛ incomeDate (records) بلا فهرس
-- مخصّص ⇒ مسحٌ لسجلات المستأجر (انظر التقرير)؛ idx الديون = PK (user_id, entity, id).
create or replace function public.money_month_fp(p_tenant uuid, p_month text)
returns table (fp text, live_count integer, max_txid bigint)
language plpgsql
stable
security definer
set search_path = public, app_private, pg_temp
as $fn$
begin
  return query
  with r as (
    select s.id as rid, s.entity as rent, s.txid as rtx, s._deleted as rdel,
           (s.payload ->> 'debtId') as rdebt,
           (substr(s.payload ->> 'date', 1, 7) = p_month) as by_date
      from public.sync_rows s
     where s.user_id = p_tenant
       and s.entity in ('records', 'prosthetics', 'expenses')
       and (
            (substr(s.payload ->> 'date', 1, 7) = p_month
             and (s.payload ->> 'date') >= p_month
             and (s.payload ->> 'date') <  p_month || 'z')
         or (s.entity = 'records'
             and substr(s.payload ->> 'incomeDate', 1, 7) = p_month)
       )
  ),
  rs as (
    select count(*)::bigint as cnt,
           coalesce(max(r.rtx), 0) as mtx,
           count(*) filter (where r.by_date and not r.rdel)::integer as live
      from r
  ),
  d as (
    select s.id as did, s.txid as dtx, s._deleted as ddel,
           coalesce(s.payload ->> 'type', '') as dtype
      from public.sync_rows s
     where s.user_id = p_tenant
       and s.entity = 'debts'
       and s.id in (select r.rdebt from r where r.rdebt is not null)
  ),
  ds as (
    select md5(string_agg(d.did || ':' || d.dtype || ':' || d.ddel::text, ','
                          order by d.did)) as h,
           max(d.dtx) as mtx
      from d
  )
  select md5(rs.cnt::text || ':' || rs.mtx::text || ':' || coalesce(ds.h, md5(''))),
         rs.live,
         greatest(rs.mtx, coalesce(ds.mtx, 0))::bigint
    from rs, ds;
end;
$fn$;

revoke all on function public.money_month_fp(uuid, text) from public, anon, authenticated;

-- ───────────────────────── RPC 1: money_month_fingerprints ─────────────────────────
create or replace function public.money_month_fingerprints(p_months text[])
returns table (month text, fp text, live_count integer, max_txid bigint)
language plpgsql
stable
security definer
set search_path = public, app_private, pg_temp
as $fn$
declare
  v_uid    uuid := auth.uid();
  v_tenant uuid;
  m        text;
begin
  if v_uid is null then
    raise exception 'money_month_fingerprints: not authenticated' using errcode = '28000';
  end if;
  if p_months is null or coalesce(array_length(p_months, 1), 0) = 0 then
    return;
  end if;
  if array_length(p_months, 1) > 36 then
    raise exception 'money_month_fingerprints: too many months' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(p_months) u(x) where u.x is null or u.x !~ '^[0-9]{4}-[0-9]{2}$') then
    raise exception 'money_month_fingerprints: bad month format' using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  -- مالك فقط (لا صفَّ عضوية). عضو/مسحوب ⇒ لا شيء.
  if v_tenant is null or v_tenant <> v_uid
     or exists (select 1 from app_private.tenant_members tm where tm.user_id = v_uid) then
    return;
  end if;
  for m in select distinct u.x from unnest(p_months) u(x) order by 1 loop
    return query
      select m, f.fp, f.live_count, f.max_txid
        from public.money_month_fp(v_tenant, m) f;
  end loop;
end;
$fn$;

-- ───────────────────────── RPC 2: get_money_snapshots ─────────────────────────
create or replace function public.get_money_snapshots(p_months text[])
returns table (clinic_key text, month text, calc_version integer,
               fields jsonb, uses_fallback boolean, doctor_pct numeric)
language plpgsql
stable
security definer
set search_path = public, app_private, pg_temp
as $fn$
declare
  v_uid     uuid := auth.uid();
  v_tenant  uuid;
  v_clinics text[];
  m         text;
  v_fp      text;
begin
  if v_uid is null then
    raise exception 'get_money_snapshots: not authenticated' using errcode = '28000';
  end if;
  if p_months is null or coalesce(array_length(p_months, 1), 0) = 0 then
    return;
  end if;
  if array_length(p_months, 1) > 36 then
    raise exception 'get_money_snapshots: too many months' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(p_months) u(x) where u.x is null or u.x !~ '^[0-9]{4}-[0-9]{2}$') then
    raise exception 'get_money_snapshots: bad month format' using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return;                                    -- مسحوب/بلا جلسة
  end if;
  v_clinics := app_private.my_clinics();       -- NULL = كل شيء؛ مصفوفة = عيادات العضو
  for m in select distinct u.x from unnest(p_months) u(x) order by 1 loop
    select f.fp into v_fp from public.money_month_fp(v_tenant, m) f;
    return query
      select s.clinic_key, s.month, s.calc_version, s.fields, s.uses_fallback, s.doctor_pct
        from public.money_month_snapshots s
       where s.user_id = v_tenant
         and s.month = m
         and s.fp = v_fp                       -- القديمة لا تُعاد أبداً
         and (v_clinics is null
              or (s.clinic_key like 'c:%'
                  and substr(s.clinic_key, 3) = any (v_clinics)));
  end loop;
end;
$fn$;

-- ───────────────────────── RPC 3: upsert_money_snapshots ─────────────────────────
create or replace function public.upsert_money_snapshots(
  p_expected_fp text, p_month text, p_rows jsonb)
returns boolean
language plpgsql
volatile
security definer
set search_path = public, app_private, pg_temp
as $fn$
declare
  v_uid    uuid := auth.uid();
  v_tenant uuid;
  v_fp     text;
  e        jsonb;
begin
  if v_uid is null then
    raise exception 'upsert_money_snapshots: not authenticated' using errcode = '28000';
  end if;
  if p_month is null or p_month !~ '^[0-9]{4}-[0-9]{2}$' then
    raise exception 'upsert_money_snapshots: bad month format' using errcode = '22023';
  end if;
  if p_expected_fp is null or p_rows is null or jsonb_typeof(p_rows) <> 'array'
     or jsonb_array_length(p_rows) > 200 then
    raise exception 'upsert_money_snapshots: bad arguments' using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  -- مالك فقط: my_tenant = auth.uid() ولا صفَّ عضوية.
  if v_tenant is null or v_tenant <> v_uid
     or exists (select 1 from app_private.tenant_members tm where tm.user_id = v_uid) then
    return false;
  end if;
  select f.fp into v_fp from public.money_month_fp(v_tenant, p_month) f;
  if v_fp is distinct from p_expected_fp then
    return false;                              -- تغيّر الشهر: لا كتابة
  end if;
  for e in select x from jsonb_array_elements(p_rows) x loop
    if jsonb_typeof(e) <> 'object'
       or not (coalesce(e ->> 'clinic_key', '') = '*' or coalesce(e ->> 'clinic_key', '') like 'c:%')
       or jsonb_typeof(e -> 'fields') <> 'object'
       or (e ->> 'calc_version') !~ '^[0-9]{1,9}$' then
      raise exception 'upsert_money_snapshots: bad row' using errcode = '22023';
    end if;
  end loop;
  insert into public.money_month_snapshots as t
         (user_id, clinic_key, month, calc_version, fields, uses_fallback, doctor_pct,
          fp, built_at, built_by)
  select v_tenant, x ->> 'clinic_key', p_month, (x ->> 'calc_version')::int, x -> 'fields',
         coalesce((x ->> 'uses_fallback')::boolean, false),
         nullif(x ->> 'doctor_pct', '')::numeric, p_expected_fp, now(), v_uid
    from jsonb_array_elements(p_rows) x
  on conflict (user_id, clinic_key, month) do update
     set calc_version = excluded.calc_version, fields = excluded.fields,
         uses_fallback = excluded.uses_fallback, doctor_pct = excluded.doctor_pct,
         fp = excluded.fp, built_at = now(), built_by = excluded.built_by;
  return true;
end;
$fn$;

-- ───────────────────────── الصلاحيات ─────────────────────────
revoke all on function public.money_month_fingerprints(text[]) from public, anon;
revoke all on function public.get_money_snapshots(text[]) from public, anon;
revoke all on function public.upsert_money_snapshots(text, text, jsonb) from public, anon;
grant execute on function public.money_month_fingerprints(text[]) to authenticated;
grant execute on function public.get_money_snapshots(text[]) to authenticated;
grant execute on function public.upsert_money_snapshots(text, text, jsonb) to authenticated;

reset lock_timeout;
