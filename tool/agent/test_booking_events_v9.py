"""Exercise booking events only in the isolated recovery drill."""
import os
from pathlib import Path
import psycopg2
host=os.environ['PGHOST']
if not (host.startswith('/tmp/phase6-ci.') or (host=='127.0.0.1' and os.getenv('GITHUB_ACTIONS')=='true' and os.getenv('PGPASSWORD')=='local_fixture_only')) or os.getenv('PGSERVICE') or os.getenv('PGHOSTADDR'):
    raise RuntimeError('Disposable fixture required')
db=psycopg2.connect(dbname='clinic_restore_check',host=host,port=5432)
c=db.cursor()
c.execute("select to_regnamespace('auth') is null and current_database()='clinic_restore_check'")
assert c.fetchone()[0], "Requires empty disposable database"
c.execute(Path('supabase/tests/fixtures/booking_delivery_local.sql.inc').read_text())
c.execute('create table app_private.clinic_close_zones(tenant_id uuid,clinic_key text,zone text)')
for version in ['0144','0145','0147','20270101032000','20270101034000','20270101102000','20270101103000','20270101104500','20270101172400','20270101172500','20270101172600']:
    if version=='20270101032000':
        c.execute('create schema clinic_rpc_v5; alter function public.get_owner_booking_alerts_v2(text,text[]) set schema clinic_rpc_v5; alter function clinic_rpc_v5.get_owner_booking_alerts_v2(text,text[]) rename to f2_get_owner_booking_alerts_v2')
    if version=='20270101172500':
        c.execute("alter function public.register_push_installation(text,text,text) set schema clinic_rpc_v5; alter function clinic_rpc_v5.register_push_installation(text,text,text) rename to f3_register_push_installation")
        c.execute("create table auth.sessions(id uuid,user_id uuid,not_after timestamptz); create function auth.jwt() returns jsonb language sql as $$ select jsonb_build_object('session_id','10000000-0000-0000-0000-000000000002') $$")
    if version=='20270101172400':
        c.execute("alter function public.get_clinic_booking_inbox_v2(bigint,bigint,integer) set schema clinic_rpc_v5; alter function clinic_rpc_v5.get_clinic_booking_inbox_v2(bigint,bigint,integer) rename to f3_get_clinic_booking_inbox_v2")
        c.execute("create function clinic_rpc_v5.require_session() returns void language sql as 'select null::void'")
    if version=='20270101103000':
        c.execute('alter function public.get_booking_event_details(uuid) set schema clinic_rpc_v5; alter function clinic_rpc_v5.get_booking_event_details(uuid) rename to f1_get_booking_event_details')
    if version=='20270101102000':
        for name,args in [('ack_booking_events_delivered','uuid[],text'),('mark_booking_push_received','uuid,uuid')]:
            c.execute(f'alter function public.{name}({args}) set schema clinic_rpc_v5; alter function clinic_rpc_v5.{name}({args}) rename to f2_{name}')
    sql=next(Path('supabase/migrations').glob(version+'_*.sql')).read_text()
    # The historic files wrap themselves in a transaction. The fixture must
    # own that transaction, or its roles and schemas leak into the next test.
    if version in ('0144','0145'):
        sql='\n'.join(line for line in sql.splitlines() if line.strip().lower() not in ('begin;','commit;'))
    c.execute(sql)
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
select clinic_rpc_v5.f2_ack_booking_events_delivered(array(select event_id from app_private.booking_events),'inbox')
""")
assert c.fetchone()[0]['acked']==[]
c.execute('select public.booking_signals_v10()')
signal,=c.fetchone()[0]['events']
assert signal['booking_id']=='0' and set(signal['booking'])=={'date'}
c.execute('select clinic_rpc_v5.f3_get_clinic_booking_inbox_v2()')
assert c.fetchone()[0]['unread']==1
c.execute("set local request.jwt.claim.sub='00000000-0000-0000-0000-000000000003'")
c.execute('select public.booking_signals_v10(),public.read_booking_batch_v9(array(select event_id from app_private.booking_events))')
assert c.fetchone()==({'events':[]},{'read':[]})
c.execute("set local request.jwt.claim.sub='00000000-0000-0000-0000-000000000002'")
def tray():
    c.execute('select clinic_rpc_v5.f1_get_booking_event_details(event_id) from app_private.booking_events order by event_seq')
    return [d['tray_eligible'] for (d,) in c.fetchall()]
assert tray()==[True]
c.execute("update public.sync_rows set payload=payload||jsonb_build_object('date',current_date+1) where id='0'")
assert tray()==[False]
c.execute("update public.sync_rows set payload=payload||jsonb_build_object('date',current_date) where id='0'")
assert tray()==[True]
c.execute('select clinic_rpc_v5.f2_mark_booking_push_received(event_id,gen_random_uuid()) from app_private.booking_events')
assert not c.fetchone()[0]['received']
c.execute('select delivered_at from app_private.booking_event_recipients')
assert c.fetchone()[0] is None
c.execute('select clinic_rpc_v5.f2_mark_booking_push_received(event_id,outbox_id) from app_private.booking_delivery_outbox')
assert c.fetchone()[0]['received']
c.execute("""
select public.read_booking_batch_v9(array(select event_id from app_private.booking_events))
""")
read,=c.fetchone()[0]['read']
c.execute("select count(*) from realtime.test_broadcasts")
prior=c.fetchone()[0]
c.execute("select public.read_booking_batch_v9(array[%s::uuid,%s::uuid])",(read,read))
assert c.fetchone()[0]['read']==[read]
c.execute("select count(*) from realtime.test_broadcasts")
assert c.fetchone()[0]==prior
assert tray()==[False]
c.execute("""
set local request.jwt.claim.sub='00000000-0000-0000-0000-000000000001';
update public.sync_rows set payload=payload||'{"status":"cancelled"}' where id='0';
update public.sync_rows set payload=payload where id='0';
select clinic_rpc_v5.f2_get_owner_booking_alerts_v2('appointments',array['0'])
""")
assert c.fetchone()[0]['events'][0]['status']=='sent'
assert events()==[('created',1),('cancelled',1)]
c.execute("set local request.jwt.claim.sub='00000000-0000-0000-0000-000000000002'")
assert tray()==[False,True]
c.execute("select public.read_booking_batch_v9(array[%s::uuid])",(read,))
assert c.fetchone()[0]['read']==[read]
c.execute("select public.booking_signals_v10()")
cancelled,=c.fetchone()[0]['events']
assert cancelled['notify_kind']=='cancelled' and cancelled['my_read_at'] is None
c.execute("insert into auth.sessions values('10000000-0000-0000-0000-000000000002',auth.uid(),null)")
c.execute("select public.register_booking_device_v10('v10_1234567890abcdef','test-token',repeat('a',43)||'=')")
assert c.fetchone()[0]['ok']
c.execute("set local request.jwt.claim.role='service_role'")
c.execute('select public.claim_booking_push_outbox()')
job,=c.fetchone()[0]['jobs']
device,=job['installations']
assert set(device['notice'])=={'name','service','time','expires'} and device['notice']['time']=='08:00'
assert job['booking_status']=='cancelled'
c.execute("update app_private.booking_delivery_outbox set state='pending' where state='leased';delete from auth.sessions")
c.execute('select public.claim_booking_push_outbox()')
assert not c.fetchone()[0]['jobs']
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
c.execute("select to_regnamespace('auth') is null and to_regnamespace('app_private') is null")
assert c.fetchone()[0], "Fixture must leave the restore database empty"
db.close()
print('PASS booking events, isolation, calendar moves and independent cancellation receipts')
