"""Run from repo root against a fresh disposable local PostgreSQL via PGHOST.
Requires psycopg2, pg_trgm and a local superuser. Standalone invocation rolls back all DDL.
Use isolated.py to also run committed multi-connection checks inside a
temporary cluster that is created and removed by the runner.
"""
from pathlib import Path
import psycopg2
import time,json,os
from concurrent.futures import ThreadPoolExecutor
from threading import Barrier

def migration(number):
    return next(Path('supabase/migrations').glob(number+'*.sql')).read_text()

db=psycopg2.connect('dbname=postgres')
assert db.info.host.startswith('/')
c=db.cursor()
def run(sql):
    c.execute(sql)
def value(sql):
    run(sql)
    return c.fetchone()[0]
def measure(sql):
    print(sql[:68])
    start=time.perf_counter()
    run(sql)
    rows=c.fetchall()
    print(round((time.perf_counter()-start)*1000,2),'ms',len(rows),'rows',len(json.dumps(rows,default=str,ensure_ascii=False).encode()),'json bytes')
    return rows

run("""
create schema app_private;
create schema auth;
create schema extensions;
create extension pg_trgm schema extensions;
create role anon;
create role authenticated;
create table auth.users(id uuid primary key);
create table app_private.tenant_members(user_id uuid);
insert into auth.users values ('00000000-0000-0000-0000-000000000001');
create function auth.uid() returns uuid language sql stable as 'select id from auth.users';
create function app_private.my_tenant() returns uuid language sql stable as 'select auth.uid()';
create function app_private.my_clinics() returns text[] language sql as 'select null::text[]';
create function app_private.require_finance() returns void language sql as 'select 1';
create table sync_rows(user_id uuid default auth.uid(), entity text,id text, payload jsonb,clinic_id text default 'A',_deleted boolean default false,txid bigint default 1,_origin text, primary key(user_id,entity,id));
create view member_sync_rows as select * from sync_rows where clinic_id='A';
set local check_function_bodies=off;
""")
run(next(Path('supabase/baselines').glob('*/money_v2.sql')).read_text().split('CREATE OR REPLACE FUNCTION public.build_money_snapshots')[0])
run('create or replace function app_private.m_rate_js'+migration('0138').split('create or replace function app_private.m_rate_js')[1].split('create or replace function public.get_money_snapshots')[0])
a=migration('0149')
run(a[:a.index('create or replace function app_private.can_reopen_month')])
run(a[a.index('create or replace function public.get_money_year'):a.index('revoke all on function app_private.can_reopen_month')])
run(migration('0151'))
run("set local check_function_bodies=on")
run("""insert into sync_rows(entity,id,payload) select 'expenses',i::text,jsonb_build_object('date','2023-01-01','amount','10.25') from generate_series(1,20000) i;
insert into sync_rows(entity,id,payload) values('records','inc','{"date":"2023-01-01","incomeDate":"2023-02-01","isAnalysis":true}');
analyze sync_rows;""")
run('''insert into sync_rows(entity,id,payload) values
 ('expenses','a','{"date":"2022-05-01","amount":"0.006"}'),
 ('expenses','b','{"date":"2022-05-02","amount":"0.006"}')''')
core="select fields->>'exp/total' from app_private.money_month_core_v2(auth.uid(),'2022-05',0) where clinic_key='*'"
reference="select fields->>'exp/total' from compute_money_month('2022-05',0) where clinic_key='*'"
assert value(core)=='1' and value(reference)=='2'
run(migration('20261225155900'))
run(migration('20261225155900'))
assert value(core)==value(reference)=='2'
run(migration('20261225160000'))
assert value("select app_private.money_live_from('2026-03-05 00:59Z')")=='2026-02'
assert value("select app_private.money_live_from('2026-03-05 01:00Z')")=='2026-03'
assert value("select app_private.money_has_activity(auth.uid(),'2023-02')")
if os.getenv('CLINIC_TEST_CLUSTER') == db.info.host:
    # Only commit inside the cluster initialized for this test process.
    assert value("show data_directory")==str(Path(db.info.host)/'data')
    run('''insert into sync_rows(entity,id,payload) select 'expenses','parallel'||i,
        jsonb_build_object('date','2022-06-01','amount','10.25') from generate_series(1,2000) i''')
    db.commit()
    gate=Barrier(6)
    def device(_):
        con=psycopg2.connect('dbname=postgres')
        try:
            with con, con.cursor() as client:
                client.execute("set local statement_timeout='12s'")
                gate.wait(timeout=5)
                client.execute("select revision,fields->>'exp/total' from read_profit_month('2022-06') where clinic_key='*'")
                return client.fetchone()
        finally:
            con.close()
    with ThreadPoolExecutor(max_workers=6) as group:
        assert list(group.map(device,range(6)))==[(1,'2050000')]*6
    assert value("select count(*) from app_private.money_month_audit where month='2022-06' and action='close'")==1
    print("Concurrent reads: 6, close events: 1")
    run("insert into app_private.money_close_queue(tenant_id,month,reason) values(auth.uid(),'2022-06','scheduled')")
    assert value("select app_private.money_close_worker()")==0
    assert value("select count(*) from app_private.money_close_queue")==0
    assert value("select max(revision) from app_private.money_month_close where month='2022-06'")==1
    print("Replayed scheduled task: revision unchanged")
q="select * from read_profit_month('2023-01')"
first=measure(q)
assert first[0][2]['exp/total']==20500000
assert measure(q)==first
run("update sync_rows set payload=payload||'{\"amount\":11}' where id='1'")
assert value('select app_private.money_close_worker()')==1
assert value('select app_private.money_close_worker()')==0
assert measure(q)[0][2]['exp/total']==20500075
measure("select * from get_money_year('2023')")
run("create function app_private.can_see_row(text,text,text,jsonb) returns boolean language sql as 'select $3=''A'''")
run(migration('0133_speed').split('-- ── 4)')[1].split('create or replace function public.search_patients_v2')[0].split('\n',1)[1])
run("create function public.norm_phone"+migration('0110').split('create function public.norm_phone')[1].split('$fn$')[0]+';')
run("""insert into sync_rows(entity,id,payload)
 select 'patients','p'||i,jsonb_build_object('name',case when i<=245 then 'أحمد علي' else 'مريم سالم '||i end,'file_code','AB'||i)
 from generate_series(1,10000) i;
 insert into sync_rows(entity,id,payload,clinic_id) values
 ('patients','target','{"name":"إيـمَان عبد الله موسى","phone":"0911234567"}','A'),
 ('patients','hidden','{"name":"إيمان عبد الله موسى"}','B');
 create index name_gin on sync_rows using gin(public.norm_name(payload->>'name') extensions.gin_trgm_ops) where entity='patients';
 create index file_gin on sync_rows using gin(lower(btrim(coalesce(payload->>'file_code',''))) extensions.gin_trgm_ops) where entity='patients';
 update sync_rows set user_id='00000000-0000-0000-0000-000000000002' where id='hidden';
 analyze sync_rows;""")
old=migration('0143')
run(old[old.index('CREATE OR REPLACE FUNCTION public.search_patients_v2'):old.index('revoke all on function public.search_patients_v2')])
query="select * from search_patients_v2('ايمان')"
measure(query)
run(migration('20261225160100'))
query=query.replace('search_patients_v2','search_patients_ranked_v4')
measure(query)
for name in ['ايمان','موسي ايمان','عبد الله','إيمان  عبد الله موسى','٠٩١١٢٣٤٥٦٧','AB241']:
    c.execute('select * from search_patients_ranked_v4(%s)',(name,))
    hits=c.fetchall()
    assert hits and hits[0][0]==('p241' if name=='AB241' else 'target') and all(x[0]!='hidden' for x in hits),name
for name in ['علي احمد','احمد علي','احمد علب']:
    cursor=(None,None,None)
    seen=set()
    while True:
        c.execute("select * from search_patients_ranked_v4(%s,%s,%s,%s,20)",(name,*cursor))
        rows=c.fetchall()
        assert len(rows)<=20
        for row in rows:
            assert row[0] not in seen
            seen.add(row[0])
            cursor=(row[4],row[5],row[0])
        if len(rows)<20:break
    assert len(seen)==245,(name,len(seen))
run("explain analyze select id from sync_rows where entity='patients' and public.norm_name(payload->>'name') like '%ايمان%'")
print(*c.fetchall(),sep='\n')
run("update sync_rows set _deleted=true where id='1' and entity='expenses'")
assert value("select app_private.money_close_worker()")==1
assert measure(q)[0][2]['exp/total']==20498975
run("""insert into sync_rows(entity,id,payload) values('records','payment','{"date":"2023-01-01","debtId":"d1"}')""")
assert value("select app_private.money_close_worker()")==1
run("""insert into sync_rows(entity,id,payload) values('debts','d1','{"date":"2022-09-01","type":"prosthetic"}')""")
assert value("select count(*) from app_private.money_close_queue where month='2023-01'")==1
run(migration('20261225165718'))
assert value("select version_no from clinic_period_versions(array['2023-01'])")==-1
run(migration('0148').split('create or replace function app_private.patient_key_of')[0])
run(migration('20261225165722'))
run("""
insert into app_private.patient_directory(tenant_id,patient_key,display_name,norm_name,clinic_ids)
select auth.uid(), 'old'||i, 'أحمد علي '||i,public.norm_name('أحمد علي '||i),array['A']
from generate_series(1,90000) i;
insert into sync_rows(entity,id,payload,clinic_id)
select 'records','oldvisit'||i,'{"patient_id":"old11","service":"زيارة"}',case when i=23 then 'B' else 'A' end
from generate_series(1,23)i;
analyze app_private.patient_directory;
""")
assert value("select count(*) from clinic_directory_search('احمد',p_clinic=>'B')")==0
first=measure("select * from clinic_directory_search('علي احمد')")
assert len(first)==20 and all(not row[6] for row in first)
c.execute("select * from clinic_directory_search('علي احمد',%s,%s,%s)",(first[-1][4],first[-1][5],first[-1][0]))
assert len({row[0] for row in first+c.fetchall()})==40
assert value("select id from clinic_directory_search('احمد علي ١١') limit 1")=='old11'
rows=measure("select * from clinic_history_page('old11','A')")
assert len(rows)==21
c.execute("select * from clinic_history_page('old11','A',%s,%s)",(rows[19][1],rows[19][0]))
assert len(c.fetchall())==2
for n in ['20261225165718','20261225165722']:
    run(next(Path('supabase/rollback').glob(n+'*')).read_text())
run(next(Path('supabase/rollback').glob('20261225160000*')).read_text())
run(next(Path('supabase/rollback').glob('20261225155900*')).read_text())
assert value(core)=='1'
run(next(Path('supabase/rollback').glob('20261225160100*')).read_text())
db.rollback()
