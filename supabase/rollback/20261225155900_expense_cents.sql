-- 0138 and SQLite round each expense before summing integer cents.
-- Preserve the installed function's remaining accounting rules and grants.
-- Abort on an unknown definition rather than overwrite a newer implementation.
set local lock_timeout='5s';
do $patch$
declare
  original text := pg_get_functiondef(
    'app_private.money_month_core_v2(uuid,text,double precision)'::regprocedure);
  before_expr text := $expr$coalesce(sum(app_private.m_c(app_private.m_exp_amt(s.payload->'amount'))),0)$expr$;
  after_expr text := $expr$app_private.m_c(coalesce(sum(app_private.m_exp_amt(s.payload->'amount')),0))$expr$;
begin
  if strpos(original,after_expr)>0 and strpos(original,before_expr)=0 then return; end if;
  if cardinality(string_to_array(original,before_expr))<>2 or strpos(original,after_expr)>0 then
    raise exception 'Review installed expense aggregate before migrating';
  end if;
  execute replace(original,before_expr,after_expr);
end $patch$;
