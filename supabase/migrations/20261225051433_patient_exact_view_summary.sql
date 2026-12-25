-- Ephemeral patient read-only summary. Exact registry identity only; never
-- assigns legacy names or modifies any data. A known exact subtotal is not a
-- final historical balance until legacy linkage is independently verified.
begin;
set local lock_timeout='5s';

-- Conservative money parser: modern cents only. Ambiguous legacy values fail
-- closed instead of being coerced differently by PostgreSQL and Dart/SQLite.
create or replace function app_private.patient_exact_cents(v jsonb)
returns numeric language sql immutable security invoker set search_path='' as $$
  select case when jsonb_typeof(v) in ('number','string')
               and (v #>> '{}') ~ '^[+-]?[0-9]+(\.[0-9]{1,2})?$'
              then (v #>> '{}')::numeric * 100 else null end;
$$;
revoke all on function app_private.patient_exact_cents(jsonb) from public,anon,authenticated;

create or replace function public.fetch_patient_exact_view_summary(p_patient_id text,p_clinic_id text default null)
returns jsonb language plpgsql stable security definer set search_path='' as $fn$
declare
  v_tenant uuid; v_clinics text[]; v_key text := nullif(btrim(p_patient_id),'');
  v_clinic text := nullif(btrim(p_clinic_id),''); v_name text; v_basic jsonb;
  v_known jsonb; v_visits integer; v_records integer; v_unlinked boolean;
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode='28000'; end if;
  v_tenant := app_private.my_tenant(); v_clinics := app_private.my_clinics();
  if v_tenant is null or not app_private.member_has_permission('patients_records') or
    (v_clinic is not null and v_clinics is not null and not(v_clinic=any(v_clinics))) then
    raise exception 'patient_summary_forbidden' using errcode='42501';
  end if;
  select s.payload->>'name', jsonb_build_object('id',s.id,'name',p.allowed->>'name',
      'phone',p.allowed->>'phone','file_code',p.allowed->>'file_code')
    into v_name,v_basic from public.sync_rows s
    cross join lateral (select app_private.project_member_payload(s.entity,s.id,s.payload) allowed) p
   where s.user_id=v_tenant and s.entity='patients' and s.id=v_key and not s._deleted
     and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload);
  if not found then raise exception 'patient_registry_unavailable' using errcode='42501'; end if;
  -- Known clinical entry count includes debt-origin visits, but not installments
  -- or analysis-only rows; standalone legacy debts are not proof of a visit.
  select count(*) filter (where not app_private.m_truthy(s.payload->'isDebtPayment')
      and not app_private.m_truthy(s.payload->'isAnalysis'))::integer,
    count(*) filter (where s.entity='records')::integer
    into v_visits,v_records from public.sync_rows s
   where s.user_id=v_tenant and s.entity in ('records','prosthetics') and not s._deleted
     and nullif(btrim(s.payload->>'patient_id'),'')=v_key and (v_clinic is null or s.clinic_id=v_clinic)
     and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload);
  select exists(select 1 from public.sync_rows s
    where s.user_id=v_tenant and s.entity in ('records','prosthetics','debts') and not s._deleted
      and nullif(btrim(s.payload->>'patient_id'),'') is null and (v_clinic is null or s.clinic_id=v_clinic)
      and nullif(btrim(s.payload->>'patient_name'),'')=btrim(v_name)
      and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)) into v_unlinked;
  -- No finance permission: still return the permitted basic fields only.
  if app_private.member_has_permission('finance') then
    with domain as materialized (
      select s.entity,s.id,s.payload p from public.sync_rows s
      where s.user_id=v_tenant and s.entity in ('records','prosthetics','debts') and not s._deleted
        and nullif(btrim(s.payload->>'patient_id'),'')=v_key and (v_clinic is null or s.clinic_id=v_clinic)
        and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)
    ), entries as materialized (
      select d.entity,d.id,d.p,app_private.m_truthy(d.p->'isDebt') debt,
        app_private.m_truthy(d.p->'isDebtPayment') payment,
        app_private.m_truthy(d.p->'isAnalysis') analysis,
        app_private.patient_exact_cents(case when app_private.m_truthy(d.p->'amount') then d.p->'amount' else coalesce(d.p->'total',d.p->'amount') end) gross
      from domain d where d.entity in ('records','prosthetics')
    ), debts as materialized (
      select d.id,d.p,app_private.patient_exact_cents(case when app_private.m_truthy(d.p->'totalAmount') then d.p->'totalAmount' else coalesce(d.p->'total',d.p->'totalAmount') end) gross,
        app_private.patient_exact_cents(d.p->'paidAmount') paid,
        app_private.patient_exact_cents(d.p->'remaining') remaining
      from domain d where d.entity='debts'
    ), links as materialized (
      select e.entity,e.id,d.id debt_id,d.paid,d.gross debt_gross
      from entries e join debts d on
        (e.entity='records' and d.p->'recordId'=coalesce(e.p->'id',to_jsonb(e.id))) or
        (e.entity='prosthetics' and d.p->'prostheticId'=coalesce(e.p->'id',to_jsonb(e.id)))
      where e.debt and not e.payment
    ), invalid as (
      select 1 from entries e where (not e.payment and e.gross is null)
        or (e.analysis and (e.debt or e.payment))
        or (e.debt and not e.payment and (select count(*) from links l where l.entity=e.entity and l.id=e.id)<>1)
        or (e.payment and not exists(select 1 from debts d where to_jsonb(d.id)=e.p->'debtId' or d.p->'id'=e.p->'debtId'))
      -- Do not present a guessed subtotal when a historical adjustment has no
      -- matching gross/paid/remaining arithmetic or a changed parent amount.
      union all select 1 from debts d where d.gross is null or d.paid is null or d.remaining is null
        or d.gross-d.paid<>d.remaining
        or (select count(*) from links l where l.debt_id=d.id)>1
      union all select 1 from entries e join links l on l.entity=e.entity and l.id=e.id
        where e.gross is distinct from l.debt_gross
    ), components as (
      -- PatientMoneyFold: debt payment rows are excluded (already accounted by
      -- debt.paidAmount); linked debt paid counted once, standalone debt once;
      -- analysis is included in gross and paid at profile display level.
      select e.gross gross,case when e.debt then l.paid else e.gross end paid,0::numeric remaining
      from entries e left join links l on l.entity=e.entity and l.id=e.id where not e.payment
      union all
      select case when exists(select 1 from links l where l.debt_id=d.id) then 0 else d.gross end,
        case when exists(select 1 from links l where l.debt_id=d.id) then 0 else d.paid end,d.remaining from debts d
    )
    select case when exists(select 1 from invalid) then null else jsonb_build_object(
      'gross',coalesce(sum(gross),0),'paid',coalesce(sum(paid),0),'remaining',coalesce(sum(remaining),0)) end
    into v_known from components;
  end if;
  return jsonb_build_object('version',1,'actor',auth.uid(),'tenant',v_tenant,'identity_scope','exact_registry_id',
    'legacy_resolution','unverified','has_unlinked_name_matches',v_unlinked,'basic',v_basic,
    'exact_visible_visit_count',v_visits,'exact_visible_record_count',v_records,'known_financial_cents',v_known,'financial_is_final',false);
end $fn$;
revoke all on function public.fetch_patient_exact_view_summary(text,text) from public,anon;
grant execute on function public.fetch_patient_exact_view_summary(text,text) to authenticated;
notify pgrst,'reload schema';
commit;
