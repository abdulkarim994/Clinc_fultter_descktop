-- 0151 — الأرباح السنوية/الشهرية: لا حساب حيّ لأشهر ماضية ضخمة داخل نداء القراءة.
-- السبب الجذري: get_money_year ⇒ get_money_months كان يحسب كل شهر غير مقفل حيّاً
-- (money_month_core_v2 ≈ 3+ ث لشهر بـ6.5 ألف سجل) و12 شهراً ≫ statement_timeout=8s
-- لدور authenticated ⇒ "canceling statement due to statement timeout" ⇒ المستخدم
-- يرى «جارٍ جلب الأشهر 0 من 12» وأصفاراً.
-- الحل (إضافي، لا يعدّل أي رقم مقفل ولا يحذف):
--  1) get_money_months: شهرٌ مقفل ⇒ من الفهرس (كما كان)؛ الشهر الحالي/المستقبلي ⇒ حيّ (شهر واحد صغير)؛
--     شهرٌ ماضٍ غير مقفل ⇒ لا حساب: يعيد صفاً source='unclosed' لتعرف الواجهة أنه ينتظر الإقفال.
--  2) request_money_close(p_months): يضع الأشهر الماضية غير المقفلة (ذات البيانات) في طابور الإقفال
--     الموجود (money_close_queue) بسبب 'backfill'؛ العامل (كل دقيقتين) يقفلها بتحقق مستقل + Audit.
-- rollback: supabase/rollback/0151_money_year_no_live_scan_request_close.sql
set local lock_timeout = '5s';

create or replace function public.get_money_months(p_months text[])
returns table(month text, clinic_key text, fields jsonb, doctor_pct numeric, source text,
              closed_at timestamptz, revision integer, pending_reclose boolean)
language plpgsql stable security definer set search_path to ''
as $function$
declare v_tenant uuid; v_cl text[]; m text; v_pct numeric;
        v_cur text := to_char(now() at time zone 'Africa/Tripoli','YYYY-MM');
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
    elsif m >= v_cur then
      return query
      select m, c.clinic_key, c.fields, v_pct, 'live'::text, null::timestamptz, 0, false
        from app_private.money_month_core_v2(v_tenant, m, v_pct::float8) c
       where (v_cl is null or (c.clinic_key like 'c:%' and substr(c.clinic_key,3) = any(v_cl)));
    else
      -- ماضٍ غير مقفل: لا نمسح آلاف الصفوف داخل نداء قراءة (مهلة 8ث).
      -- 'empty' = لا بيانات مالية في الشهر أصلاً (صفر مؤكَّد)، 'unclosed' = ينتظر الإقفال.
      if exists (select 1 from public.sync_rows s where s.user_id=v_tenant
                  and s.entity in ('records','prosthetics','expenses') and not s._deleted
                  and substr(s.payload->>'date',1,7)=m) then
        return query select m, ''::text, '{}'::jsonb, v_pct, 'unclosed'::text, null::timestamptz, 0, true;
      else
        return query select m, ''::text, '{}'::jsonb, v_pct, 'empty'::text, null::timestamptz, 0, false;
      end if;
    end if;
  end loop;
end $function$;

create or replace function public.request_money_close(p_months text[])
returns integer
language plpgsql volatile security definer set search_path to ''
as $function$
declare v_tenant uuid; v_n integer := 0; m text;
        v_cur text := to_char(now() at time zone 'Africa/Tripoli','YYYY-MM');
begin
  perform app_private.require_finance();
  v_tenant := app_private.my_tenant();
  if v_tenant is null then return 0; end if;
  if coalesce(array_length(p_months,1),0) = 0 or array_length(p_months,1) > 24 then
    raise exception 'request_money_close: 1..24 months' using errcode='22023'; end if;
  for m in select distinct x from unnest(p_months) x where x ~ '^[0-9]{4}-(0[1-9]|1[0-2])$' and x < v_cur loop
    continue when exists (select 1 from app_private.money_month_close c where c.tenant_id=v_tenant and c.month=m);
    continue when exists (select 1 from app_private.money_month_reopen r where r.tenant_id=v_tenant and r.month=m and r.status in ('open','closing','verification_failed'));
    continue when not exists (select 1 from public.sync_rows s where s.user_id=v_tenant
                   and s.entity in ('records','prosthetics','expenses') and not s._deleted
                   and substr(s.payload->>'date',1,7)=m);
    insert into app_private.money_close_queue(tenant_id, month, reason)
    values (v_tenant, m, 'backfill') on conflict (tenant_id, month) do nothing;
    if found then v_n := v_n + 1; end if;
  end loop;
  return v_n;
end $function$;

revoke all on function public.request_money_close(text[]) from public, anon;
grant execute on function public.request_money_close(text[]) to authenticated;
revoke all on function public.get_money_months(text[]) from public, anon;
grant execute on function public.get_money_months(text[]) to authenticated;
notify pgrst, 'reload schema';
