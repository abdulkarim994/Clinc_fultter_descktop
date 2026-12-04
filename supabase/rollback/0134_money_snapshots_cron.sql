-- ============================================================================
--  rollback 0134 — إيقافُ بناء اللقطات على الخادم
-- ============================================================================
--  لا نعيد compute_money_month إلى نسخة 0133 المعطوبة: إصلاحُ `c.fc ⇒ c.pd`
--  إصلاحُ علةٍ لا ميزة، ويبقى بعد التراجع. التراجعُ يوقف الجدولة ويحذف الباني فقط.
-- ============================================================================

do $do$
begin
  if exists (select 1 from cron.job where jobname = 'money-snapshots-15m') then
    perform cron.unschedule('money-snapshots-15m');
  end if;
end
$do$;

drop function if exists public.build_money_snapshots(integer);
