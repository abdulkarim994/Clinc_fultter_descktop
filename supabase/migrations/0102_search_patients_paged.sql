-- 0102 — بحث المرضى الخادميّ المقسَّم (م475/ه-2).
--
-- يبحث في مرضى الحساب الحالي فقط (auth.uid())، بثلاثة مسارات:
--   p_kind = 'name'  : الاسم (احتواء، بلا حساسية لحالة الأحرف)
--   p_kind = 'phone' : الهاتف بالتطبيع نفسه (norm_phone) — يستعمل الفهرس
--                      idx_sync_rows_patient_phone
--   p_kind = 'file'  : رقم الملف بالبادئة (كما byFileCodePrefix محلياً)
-- الصفحات keyset على id (p_after_id = آخر معرّف استُلم)، والسقف 1..50.
-- SECURITY INVOKER + STABLE: لا تكتب ولا تتجاوز RLS. anon ممنوع.

create or replace function public.search_patients_paged(
  p_q text,
  p_kind text,
  p_after_id text default null,
  p_limit integer default 25
)
returns setof public.sync_rows
language sql
stable
security invoker
set search_path = public, extensions, pg_temp
as $$
  select *
  from public.sync_rows
  where user_id = auth.uid()
    and entity = 'patients'
    and _deleted = false
    and (p_after_id is null or id > p_after_id)
    and (
      (p_kind = 'phone'
         and nullif(public.norm_phone(p_q), '') is not null
         and public.norm_phone(payload->>'phone') = public.norm_phone(p_q))
      or
      (p_kind = 'file'
         and nullif(btrim(p_q), '') is not null
         and upper(coalesce(payload->>'file_code', ''))
             like upper(btrim(p_q)) || '%')
      or
      (p_kind = 'name'
         and nullif(btrim(p_q), '') is not null
         and strpos(lower(coalesce(payload->>'name', '')),
                    lower(btrim(p_q))) > 0)
    )
  order by id
  limit greatest(1, least(coalesce(p_limit, 25), 50));
$$;

revoke all on function public.search_patients_paged(text, text, text, integer)
  from public, anon;
grant execute on function public.search_patients_paged(text, text, text, integer)
  to authenticated;
