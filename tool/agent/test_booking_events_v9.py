"""Exercise booking events only in the isolated recovery drill."""
import os
from pathlib import Path
import psycopg2
host=os.environ['PGHOST']
if not (host.startswith('/tmp/phase6-ci.') or (host=='127.0.0.1' and os.getenv('GITHUB_ACTIONS')=='true' and os.getenv('PGPASSWORD')=='local_fixture_only')) or os.getenv('PGSERVICE') or os.getenv('PGHOSTADDR'):
    raise RuntimeError('Disposable fixture required')
db=psycopg2.connect(dbname='clinic_restore_check',host=host,port=5432)
c=db.cursor()
c.execute(Path('supabase/tests/fixtures/booking_delivery_local.sql.inc').read_text())
c.execute('create table app_private.clinic_close_zones(tenant_id uuid,clinic_key text,zone text)')
for version in ['0144','0145','0147','20270101032000','20270101034000']:
    if version=='20270101032000':
        c.execute('create schema clinic_rpc_v5; alter function public.get_owner_booking_alerts_v2(text,text[]) set schema clinic_rpc_v5; alter function clinic_rpc_v5.get_owner_booking_alerts_v2(text,text[]) rename to f2_get_owner_booking_alerts_v2')
    c.execute(next(Path('supabase/migrations').glob(version+'_*.sql')).read_text())
c.execute("""
set local timezone='Africa/Tripoli';
set local request.jwt.claim.sub='00000000-0000-0000-0000-000000000001';
insert into auth.users select ('00000000-0000-0000-0000-00000000000'||i)::uuid,'test' from generate_series(1,3) i;
insert into app_private.tenant_members(user_id,tenant_id,role) select id,auth.uid(),'clinic' from auth.users where id<>auth.uid();
insert into app_private.member_clinics select user_id,case when user_id::text like '%2' then 'A' else 'B' end from app_private.tenant_members;
insert into public.sync_rows(user_id,entity,id,clinic_id,payload)
 select auth.uid(),'appointments',i::text,'A',jsonb_build_object('date',current_date+i,'status','pending') from generate_series(0,1) i;
update public.sync_rows set payload=payload||jsonb_build_object('date',current_date,'time','08:00');
update public.sync_rows set payload=payload||'{"status":"completed"}' where id='1';
""")
def events():
    c.execute('select notify_kind,cardinality(recipient_ids) from app_private.booking_events order by event_seq')
    return c.fetchall()
assert events()==[('created',1)]
c.execute("""
set local request.jwt.claim.sub='00000000-0000-0000-0000-000000000002';
select public.read_booking_batch_v9(array(select event_id from app_private.booking_events))
""")
assert len(c.fetchone()[0]['read'])==1
c.execute("""
set local request.jwt.claim.sub='00000000-0000-0000-0000-000000000001';
update public.sync_rows set payload=payload||'{"status":"cancelled"}' where id='0';
update public.sync_rows set payload=payload where id='0';
select clinic_rpc_v5.f2_get_owner_booking_alerts_v2('appointments',array['0'])
""")
assert c.fetchone()[0]['events'][0]['status']=='sent'
assert events()==[('created',1),('cancelled',1)]
c.execute("""
select count(*),bool_and(b.private and b.topic='clinic-inbox:'||o.recipient_id::text
   and o.event_id::text=b.payload->>'event_id'
   and jsonb_object_length_check=2)
from realtime.test_broadcasts b
join app_private.booking_delivery_outbox o on o.outbox_id::text=b.payload->>'delivery_id'
cross join lateral (select count(*) jsonb_object_length_check from jsonb_object_keys(b.payload)) k
where b.event='booking_tray_v9'
""")
assert c.fetchone()==(2,True)
db.rollback()
print('PASS booking events, isolation, calendar moves and independent cancellation receipts')
