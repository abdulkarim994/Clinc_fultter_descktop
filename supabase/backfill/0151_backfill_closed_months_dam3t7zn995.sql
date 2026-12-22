-- Backfill إضافي ومتكرر الأمان (idempotent) لأشهر حساب dam3t7zn995@gmail.com المنتهية.
-- لا حذف، لا تعديل لأي شهر مقفل (on conflict do nothing + استبعاد المقفل)، الشهر الحالي لا يُمسّ.
-- التنفيذ الفعلي بيد money_close_worker (كل دقيقتين، ميزانية 60ث، تحقق مستقل + سجل تدقيق close/verify_ok).
insert into app_private.money_close_queue(tenant_id, month, reason)
select 'c5ba1db0-666c-4657-b705-14d528d7bedf'::uuid, m, 'backfill'
  from (select to_char(d,'YYYY-MM') m from generate_series('2025-06-01'::date,'2026-08-01'::date,interval '1 month') d) g
 where m < to_char(now() at time zone 'Africa/Tripoli','YYYY-MM')
   and not exists (select 1 from app_private.money_month_close c
                    where c.tenant_id='c5ba1db0-666c-4657-b705-14d528d7bedf' and c.month=g.m)
on conflict (tenant_id, month) do nothing;
