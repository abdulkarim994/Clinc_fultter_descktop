"""Compare the indexed tail against the actual projection in an isolated transaction."""
import os
from pathlib import Path
import psycopg2

host = os.environ["PGHOST"]
if not (host.startswith("/tmp/phase6-ci.") or (
        host == "127.0.0.1" and os.getenv("GITHUB_ACTIONS") == "true"
        and os.getenv("PGPASSWORD") == "local_fixture_only")) or os.getenv("PGSERVICE") or os.getenv("PGHOSTADDR"):
    raise RuntimeError("Disposable fixture required")
db = psycopg2.connect(dbname="clinic_restore_check",host=host,port=5432)
c = db.cursor()
c.execute("select to_regnamespace('app_private') is null and to_regclass('public.sync_rows') is null")
assert c.fetchone()[0]
c.execute("""
create schema app_private;
create schema clinic_rpc_v5;
create table public.sync_rows(user_id uuid,entity text,id text,payload jsonb,clinic_id text,
    _hlc text,_deleted boolean,_origin text,server_seq bigint,updated_at timestamptz,txid bigint);
create function app_private.my_tenant() returns uuid language sql stable as $$
    select case when current_setting('test.mode') <> 'revoked'
      then '00000000-0000-0000-0000-000000000001'::uuid end $$;
create function app_private.my_clinics() returns text[] language sql stable as $$
    select case when current_setting('test.mode')='clinic' then array['A'] end $$;
create function app_private.client_session_v5() returns boolean language sql stable as $$
    select current_setting('test.mode') <> 'expired' $$;
create function app_private.can_see_row(text,text,text,jsonb) returns boolean language sql stable as $$
    select $1 <> 'forbidden' and $2 not like '%7' $$;
create function app_private.project_member_payload(text,text,jsonb) returns jsonb language sql stable as $$
    select $3 - 'sensitive' $$;
insert into public.sync_rows select
    ('00000000-0000-0000-0000-00000000000'||owner_id)::uuid,
    (array['settings','patients','records','appointments','forbidden'])[1+i%5],
    i::text,'{"sensitive":true,"value":1}'::jsonb,
    (array['A','B',null])[1+i%3],i::text,i%8=0,null,i,now(),i/5
    from generate_series(1,3000) i cross join generate_series(1,2) owner_id;
""")
for version in ['20270101033000','20270101223400']:
    c.execute(next(Path('supabase/migrations').glob(version+'_*.sql')).read_text())
for scope in ('owner','clinic','revoked','expired'):
    c.execute('select set_config(%s,%s,true)',('test.mode',scope))
    for n in (None,-1,100,2001):
        c.execute("""select * from app_private.clinic_projection_v1
            where app_private.client_session_v5() order by txid desc, server_seq desc
            limit least(greatest(coalesce(%s,1000),1),2000)""",(n,))
        expected=c.fetchall()
        c.execute('select * from clinic_rpc_v5.f1_pull_tail(%s)',(n,))
        rows=c.fetchall()
        assert rows==expected, (scope,n,len(rows),len(expected))
        if scope in ('expired','revoked'):
            assert not rows
        elif scope=='clinic':
            assert all('sensitive' not in r[3] and r[1]!='forbidden' for r in rows)
c.execute("""
do $$begin
if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated; end if;
if not exists(select 1 from pg_roles where rolname='anon') then create role anon; end if;
end$$;
create function public.bootstrap_window(date,integer,text,text,bigint,integer,date)
returns jsonb language sql stable as $$
select case when current_setting('test.mode')='expired'
then '{"error":"expired"}'::jsonb
else jsonb_build_object('rows',jsonb_build_array(jsonb_build_object('id','center'),
    jsonb_build_object('id','cfg:s:logo')),'next',jsonb_build_object('phase',
    case when $6<2 then 1 else 2 end),'high_water',coalesce($5,10)) end $$;
create function public.pull_tail(integer) returns setof public.sync_rows language sql stable as $$
select * from clinic_rpc_v5.f1_pull_tail($1) $$;
insert into public.sync_rows values('00000000-0000-0000-0000-000000000001','settings','cfg:s:logo',
   '{}',null,'logo-version',false,null,4000,now(),4000);
""")
c.execute(next(Path('supabase/migrations').glob('*_startup_logo.sql')).read_text())
for scope in ('expired','owner'):
    c.execute('select set_config(%s,%s,true)',('test.mode',scope))
    c.execute("""select public.startup_settings_v11(current_date,null,2000,false),
        public.startup_settings_v11(current_date,10,2000,true),
        public.startup_settings_v11(current_date,null,1,false)""")
    small,logo,paged=c.fetchone()
    if scope=='expired':
        assert small==logo==paged=={'error':'expired'}
    else:
        assert small['deferred_logo'] and not paged['deferred_logo']
        assert logo['rows']==[{'id':'cfg:s:logo'}]
        assert small['rows']+logo['rows']==paged['rows']
    for version in [None,'old','logo-version']:
        c.execute('select id from public.startup_tail_v11(2,%s)',(version,))
        ids=[r[0] for r in c.fetchall()]
        if scope=='expired':
            assert not ids
        elif version=='logo-version':
            assert ids==['3000']
        else:
            assert ids==['cfg:s:logo','3000']
c.execute("update public.sync_rows set _deleted=true where id='cfg:s:logo'")
c.execute("select _deleted from public.startup_tail_v11(1,'logo-version')")
assert c.fetchone()==(True,)
for name in ('startup_settings_v11(date,bigint,integer,boolean)','startup_tail_v11(integer,text)'):
    c.execute("select has_function_privilege('anon',%s,'execute'),has_function_privilege('authenticated',%s,'execute')",(name,name))
    assert c.fetchone()==(False,True)
db.rollback()
db.close()
print('PASS indexed tail, tenant isolation, projection, session, tombstones and ordering')
