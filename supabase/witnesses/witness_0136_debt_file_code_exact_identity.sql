-- SOURCE WITNESS ONLY: NOT EXECUTED. Not PostgreSQL/RLS/runtime proof.
-- For a separately authorized DISPOSABLE database with prerequisites + 0136.
-- Never execute against production. Auth users/rows below are synthetic.
-- psql users should enable ON_ERROR_STOP: assertions fail closed, and rollback
-- ensures no fixture persists. This script does not apply any migration.

begin;

do $$
declare
  v_a uuid := gen_random_uuid();
  v_b uuid := gen_random_uuid();
  v_ids text[];
  v_count integer;
begin
  insert into auth.users (id, instance_id, aud, role, email)
  values
    (v_a, '00000000-0000-0000-0000-000000000000', 'authenticated',
     'authenticated', v_a::text || '@example.invalid'),
    (v_b, '00000000-0000-0000-0000-000000000000', 'authenticated',
     'authenticated', v_b::text || '@example.invalid');

  insert into public.sync_rows (user_id, entity, id, payload, _hlc, _deleted)
  values
    (v_a, 'patients', 'P1',
     '{"name":"Agent09 same name","file_code":"SAME"}', '1700000000000:1', false),
    (v_a, 'patients', 'P2',
     '{"name":"Agent09 renamed exact P2","file_code":"SAME"}', '1700000000000:2', false),
    (v_a, 'patients', 'Pgone',
     '{"name":"Agent09 same name","file_code":"DELETED"}', '1700000000000:3', true),
    (v_b, 'patients', 'Pmissing',
     '{"name":"Agent09 same name","file_code":"FOREIGN"}', '1700000000000:4', false),
    (v_a, 'debts', 'd-exact1',
     '{"name":"Agent09 same name","patient_id":"P1","date":"2026-12-06","totalAmount":100,"paidAmount":40}',
     '1700000000000:5', false),
    (v_a, 'debts', 'd-exact2',
     '{"name":"Agent09 same name","patient_id":"P2","date":"2026-12-06","totalAmount":100,"paidAmount":40}',
     '1700000000000:6', false),
    (v_a, 'debts', 'd-legacy',
     '{"name":"Agent09 same name","date":"2026-12-06","totalAmount":100,"paidAmount":40}',
     '1700000000000:7', false),
    (v_a, 'debts', 'd-missing',
     '{"name":"Agent09 same name","patient_id":"Pmissing","date":"2026-12-06","totalAmount":100,"paidAmount":40}',
     '1700000000000:8', false),
    (v_a, 'debts', 'd-tombstone',
     '{"name":"Agent09 same name","patient_id":"Pgone","date":"2026-12-06","totalAmount":100,"paidAmount":40}',
     '1700000000000:9', false),
    (v_b, 'debts', 'd-foreign',
     '{"name":"Agent09 same name","patient_id":"Pmissing","date":"2026-12-06","totalAmount":100}',
     '1700000000000:10', false);

  -- BOTH JWT claims and role are necessary: never certify a bypass-role query.
  perform set_config('request.jwt.claims',
    json_build_object('sub', v_a, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);

  select array_agg(d.id order by d.date desc, d.id asc) into v_ids
    from public.search_debts(p_q => 'Agent09 same name', p_limit => 21) d;
  if v_ids is distinct from
     array['d-exact1', 'd-exact2', 'd-legacy', 'd-missing', 'd-tombstone']::text[] then
    raise exception '0136: wrong exact debt identities or tenant leakage';
  end if;

  -- Different exact patient IDs sharing a file code must BOTH remain present;
  -- P2's registry rename must not prevent its exact identity projection.
  select count(*) into v_count
    from public.search_debts(p_q => 'Agent09 same name', p_limit => 21) d
    where (d.id = 'd-exact1' and d.patient_id = 'P1' and d.file_code = 'SAME')
       or (d.id = 'd-exact2' and d.patient_id = 'P2' and d.file_code = 'SAME');
  if v_count <> 2 then
    raise exception '0136: exact/duplicate-code holders lost or misprojected';
  end if;

  select count(*) into v_count
    from public.search_debts(p_q => 'Agent09 same name', p_limit => 21) d
    where d.id in ('d-legacy', 'd-missing', 'd-tombstone')
      and d.file_code is null;
  if v_count <> 3 then
    raise exception '0136: code borrowed from a namesake, tombstone or foreign tenant';
  end if;

  select count(*) into v_count
    from public.search_debts(p_q => 'Agent09 same name', p_limit => 21) d
    where d.total_amount = 100 and d.paid_amount = 40
      and d.remaining = 60 and d.status = 'partial';
  if v_count <> 5 then
    raise exception '0136: existing financial/status projection changed';
  end if;

  select array_agg(d.id order by d.id) into v_ids
    from public.search_debts(
      p_q => 'Agent09 same name', p_from => '2026-12-06', p_to => '2026-12-06',
      p_status => 'open', p_after_date => '2026-12-06', p_after_id => 'd-legacy',
      p_limit => 21) d;
  if v_ids is distinct from array['d-missing', 'd-tombstone']::text[] then
    raise exception '0136: existing date/status/keyset behavior changed';
  end if;

  raise notice '0136 witness assertions passed (transaction will roll back)';
end $$;

rollback;
