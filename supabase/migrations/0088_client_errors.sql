-- ============================================================================
--  0088 — م331 — أخطاءُ العميل تصل إلى المالك
-- ============================================================================
--
--  لماذا
--  ─────
--  قرارُ المالك 2026-09-03: يُعطي التطبيقَ لأصدقائه في عياداتٍ صغيرة. وحين
--  ينكسر شيءٌ عند صديقه **لا يعلم**: `recordError` يكتب في `errors.log` على
--  جهازِ الصديق ولا شيءَ يرفعه. وتجربةٌ لا تُبلّغ صاحبَها بما انكسر ليست
--  تجربة.
--
--  🔴 ولماذا جدولٌ منفصلٌ لا `audit_log`
--  ────────────────────────────────────
--  `audit_log` سجلٌّ **طبّيٌّ قانونيٌّ** لمن اطّلع على أيِّ مريض، مُلحَقٌ فقط
--  بالتصميم (0026). وانهيارٌ متكرّرٌ عند جهازٍ واحدٍ يُغرقه بمئات الصفوف
--  فيُفسد قيمتَه، ويجعل استخراجَ «من رأى هذا المريض» أصعبَ دفاعاً. فصلُ
--  الجدولين يُبقي لكلٍّ دلالتَه وحجمَه وعمرَه.
--
--  ما يُرفع
--  ────────
--  نصٌّ **منقّىً على الجهاز قبل الكتابة** (`redactPhi`): البريدُ والأسماءُ
--  العربيةُ وكلُّ تتابعِ أربعةِ أرقامٍ فأكثر تُستبدَل بعلامات. فلا اسمَ
--  مريضٍ ولا هاتفَ ولا مبلغَ يغادر الجهاز — وحارسٌ في الحزمة يُثبته.
--
--  الحجمُ محسوب: ~400 بايت للصفّ × سقفِ 20 صفاً لكلِّ جهازٍ يومياً × 5 أجهزة
--  ≈ أقلُّ من ربع ميغابايت شهرياً. ومع تقليمٍ بعد 12 شهراً يبقى مُحاصَراً.
-- ============================================================================

create table if not exists public.client_errors (
  id          text        not null,
  user_id     uuid        not null default auth.uid(),
  at          timestamptz not null,
  type        text        not null,
  context     text,
  message     text,
  stack       text,
  device_id   text,
  app_version text,
  platform    text,
  received_at timestamptz not null default now(),
  primary key (user_id, id)
);

create index if not exists idx_client_errors_user_at
  on public.client_errors (user_id, at desc);
create index if not exists idx_client_errors_type
  on public.client_errors (user_id, type);

alter table public.client_errors enable row level security;

-- كلُّ حسابٍ يكتب أخطاءَه ويقرؤها؛ والمالكُ (is_admin) يقرأ الكلَّ. ولا
-- تعديلَ ولا حذفَ لأحد: تقريرٌ لا يُحرَّر — نفسُ منطق 0026.
drop policy if exists client_errors_insert_own on public.client_errors;
create policy client_errors_insert_own on public.client_errors
  for insert to authenticated
  with check (user_id = (select auth.uid()));

drop policy if exists client_errors_select_own on public.client_errors;
create policy client_errors_select_own on public.client_errors
  for select to authenticated
  using (user_id = (select auth.uid()) or (select is_admin()));

revoke update, delete, truncate on table public.client_errors
  from anon, authenticated;

-- ── دفعُ دفعةٍ — نظيرُ push_audit حرفاً ──────────────────────────────────
--  SECURITY INVOKER: RLS هو الحاكم، لا الدالّة.
--  on conflict do nothing: العميلُ قد يُعيد إرسالَ ما وصل (قصُّ الملفِّ أو
--  ضياعُ العلامة) — فالتكرارُ يُتجاهَل بلا خطأ.
create or replace function public.push_client_errors(p_rows jsonb)
returns int
language plpgsql
security invoker
set search_path to 'public', 'extensions', 'pg_temp'
as $$
declare
  v_uid uuid := auth.uid();
  v_inserted int;
begin
  if v_uid is null then
    raise exception 'غير مصادَق';
  end if;
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    return 0;
  end if;
  if jsonb_array_length(p_rows) > 200 then
    raise exception 'دفعة أكبر من المسموح (200)';
  end if;

  with ins as (
    insert into public.client_errors
      (id, user_id, at, type, context, message, stack,
       device_id, app_version, platform)
    select
      e->>'id',
      v_uid,
      to_timestamp((e->>'at')::bigint / 1000.0),
      left(coalesce(e->>'type', '?'), 200),
      left(e->>'context', 500),
      left(e->>'message', 2000),
      left(e->>'stack', 4000),
      left(e->>'device_id', 100),
      left(e->>'app_version', 50),
      left(e->>'platform', 30)
    from jsonb_array_elements(p_rows) as e
    where e->>'id' is not null
      and e->>'at' ~ '^[0-9]+$'
    on conflict (user_id, id) do nothing
    returning 1
  )
  select count(*) into v_inserted from ins;

  return v_inserted;
end;
$$;

comment on function public.push_client_errors(jsonb) is
  'م331 — دفعُ أخطاء العميل (منقّاةً على الجهاز). SECURITY INVOKER — RLS هو الحاكم.';

revoke all on function public.push_client_errors(jsonb) from public, anon;
grant execute on function public.push_client_errors(jsonb) to authenticated;

-- ── قراءةُ المالك: الأخطاءُ مجمّعةً بالنوع في مدّةٍ ─────────────────────
create or replace function public.admin_errors_digest(p_hours int default 24)
returns table (
  type text, n bigint, devices bigint, versions text,
  first_at timestamptz, last_at timestamptz, sample text
)
language sql
security definer
set search_path to ''
as $$
  select e.type,
         count(*)                              as n,
         count(distinct e.device_id)           as devices,
         string_agg(distinct e.app_version, ', ') as versions,
         min(e.at)                             as first_at,
         max(e.at)                             as last_at,
         (array_agg(e.message order by e.at desc))[1] as sample
    from public.client_errors e
   where public.is_admin()
     and e.at > now() - make_interval(hours => greatest(coalesce(p_hours, 24), 1))
   group by e.type
   order by n desc;
$$;

revoke all on function public.admin_errors_digest(int) from public, anon;
grant execute on function public.admin_errors_digest(int) to authenticated;

-- ── تقليمٌ شهريّ: 12 شهراً تكفي لتشخيصٍ، والأقدمُ عبء ───────────────────
do $$
begin
  perform cron.unschedule('client_errors_ttl_monthly');
  raise notice 'م331: أُلغيت وظيفةٌ سابقة';
exception when others then
  raise notice 'م331: لا وظيفةَ سابقة';
end $$;

select cron.schedule(
  'client_errors_ttl_monthly',
  '25 3 1 * *',
  $cron$ delete from public.client_errors where at < now() - interval '12 months'; $cron$
);

-- تحقّقٌ فوريّ.
select (select count(*) from public.client_errors) as rows_now,
       (select count(*) from cron.job
         where jobname = 'client_errors_ttl_monthly') as ttl_job;
