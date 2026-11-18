-- Rollback لـ 0115_fetch_entity_month_range.sql
-- يعيد تعريف fetch_entity_month السابق حرفياً (كما هو موثَّق في ترويسة 0115)
-- مع الإبقاء على سحب التنفيذ عن public/anon.
begin;

create or replace function public.fetch_entity_month(
  p_entity text,
  p_month text,
  p_limit integer default 5000
)
returns setof public.sync_rows
language sql
stable
security invoker
set search_path to 'public', 'extensions', 'pg_temp'
as $f$
  select *
  from public.sync_rows
  where user_id = auth.uid()
    and entity = p_entity
    and _deleted = false
    and (payload->>'date') like p_month || '%'
  order by (payload->>'date')
  limit least(coalesce(p_limit, 5000), 20000);
$f$;

revoke all on function public.fetch_entity_month(text, text, integer) from public, anon;
grant execute on function public.fetch_entity_month(text, text, integer) to authenticated;

commit;
