"""Run only against an empty disposable PostgreSQL database (test-drill harness)."""
import os
from pathlib import Path
import psycopg2

host = os.environ['PGHOST']
local_cluster = host.startswith('/tmp/phase6-ci.')
ci_service = (host == '127.0.0.1' and os.getenv('GITHUB_ACTIONS') == 'true'
              and os.getenv('PGPASSWORD') == 'local_fixture_only')
if not (local_cluster or ci_service) or os.getenv('PGHOSTADDR') or os.getenv('PGSERVICE'):
    raise RuntimeError('This test requires an isolated PostgreSQL fixture.')
db = psycopg2.connect(dbname='clinic_restore_check', host=host, port=5432)

c = db.cursor()

c.execute("""
create schema app_private; create schema clinic_rpc_v5;create role authenticated;create role anon;
create table public.sync_rows(user_id uuid,entity text,id text,payload jsonb,clinic_id text,_hlc text,server_seq bigint, primary key(user_id,entity,id));
create table app_private.clinic_close_zones(tenant_id uuid,clinic_key text,zone text);
create function public.norm_name(text) returns text language sql as $$select $1$$;
create function clinic_rpc_v5.f1_apply_changes(ops jsonb) returns jsonb language plpgsql as $$
declare v_payload jsonb; v_fin_seq bigint;v_fin_hlc text;did_apply boolean:=true;cur sync_rows%rowtype; v_cur_found boolean:=false;
begin
 select * into cur from sync_rows where id='1';
 if found and ops->>'replay'='1' then
 v_cur_found:=true;
 return jsonb_build_object('skipped', true);
 end if;
 insert into sync_rows(user_id,entity,id,payload) values ('00000000-0000-0000-0000-000000000001','expenses','1',ops)
 on conflict (user_id,entity,id) do update set payload=excluded.payload
 returning server_seq, _hlc into v_fin_seq, v_fin_hlc;
 return jsonb_build_object('applied', did_apply);
end $$;
insert into sync_rows(user_id,entity,id,payload)
values ('00000000-0000-0000-0000-000000000001', 'expenses', 'old',
        '{"created_at":"2020-02-11 11:05:00"}');
""")
c.execute(Path('supabase/migrations/20261231134500_ledger_booking.sql').read_text())
c.execute("""select clinic_rpc_v5.f1_apply_changes('{"created_at":"1900-01-01","ledgerUtc":"fake","ledgerPending":1}')""")
a=c.fetchone()[0]
assert a['ledgerUtc'].endswith('Z') and a['ledgerOffset']==120
c.execute("""select clinic_rpc_v5.f1_apply_changes('{}')""")
assert a==c.fetchone()[0]
c.execute("""select clinic_rpc_v5.f1_apply_changes('{"replay":1}')""")
assert c.fetchone()[0]['ledgerUtc']==a['ledgerUtc']
c.execute("""select app_private.patient_key_of('appointments','1','{"freeBooking":1,"name":"A"}'), app_private.patient_key_of('appointments','2','{"patient_id":"p"}')""")
assert c.fetchone()==(None,'p')
# A different centre offset is saved with every new transaction, never
# recalculated for a previous receipt or assigned when an old row is edited.
c.execute("""
    insert into app_private.clinic_close_zones values
      ('00000000-0000-0000-0000-000000000001','*','Asia/Kathmandu');
    update sync_rows set payload='{"created_at":"2030-01-01"}'
    where id='old' returning payload;
""")
assert c.fetchone()[0] == {'created_at': '2020-02-11 11:05:00'}
c.execute("select clinic_rpc_v5.f1_apply_changes('{}')")
assert c.fetchone()[0] == a
for entity in ('records', 'prosthetics', 'debts', 'expenses'):
    c.execute("""
        insert into sync_rows(user_id,entity,id,payload)
        values ('00000000-0000-0000-0000-000000000001',%s,'2',
                '{"ledgerPending":1,"amount":1.25}') returning payload
    """, (entity,))
    row = c.fetchone()[0]
    assert 'ledgerPending' not in row and row['ledgerOffset'] == 345
    assert row['amount'] == 1.25 and row['created_at'] == row['ledgerUtc']
db.rollback()
print('clock and booking tests passed')
